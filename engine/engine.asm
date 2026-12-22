; engine.asm -- Perfect Earth astronomy engine (library). INCLUDE this from the game; it needs memory_manager.asm, constants.inc and
; star_catalogue.inc in the same folder. Memory map and hardware claims: ENGINE_MEMORY_MAP.md. Interface: GAME_INTERFACE.md.
;   $6000-$7FFF slot 3  engine code (this file)           $C000-$DFFF slot 6  data pages (ENG_A_PAGE permanent, ENG_B_PAGE inside PLANET_KEP)
;   $E000-$FFFF slot 7  variables, sky lists, star cache, then the stack (stack_top) and the IM2 pieces
; Pages are 8 KB physical pages; 40 and 41 are one 16 KB bank (20), clear of the ULA screen (bank 5), Layer 2 (banks 9 to 13) and the
; boot banks. Change the two EQUs together if the target needs other pages. The sky drawing borrows slot 0 for Layer 2 pixels and gives it
; back through MMU_MapPage / MMU_RestorePage; call the sky routines with interrupts disabled if slot 0 holds interrupt code.
ENG_A_PAGE EQU 40
ENG_B_PAGE EQU 41
stack_top EQU $FDF0                    ; DeZog's launch.json uses this label as topOfStack
INV_PI          EQU 10430               ; 32768 / pi
HA_OFF  EQU DAY_OFFSET_MIN_INT*65536+DAY_OFFSET_MIN_FRAC16+(SITE_LON_MIN_Q8-65536)*256
LUN_N0  EQU 50501
PREC_ANCHOR16 EQU 36918
TP_RSQ4 EQU 2383                        ; Sun radius, Q4: 32768 / 220 * 16
        INCLUDE "engine/engine_state.asm"          ; state addresses of the calendar module (EQUs only)
        MMU 6, ENG_A_PAGE
        ORG $C000
        INCLUDE "engine/star_catalogue.inc"        ; STAR_COUNT and STAR_TABLE (first, because STAR_COUNT sizes the cache)
        INCLUDE "engine/constants.inc"             ; tables and test vectors in page A; ends by switching the assembler to page B for the Kepler tables
        ORG $6000
; ---------------------------------------------------------------- MULFRAC
; In : A = clock index (CLK_SOLAR_YEAR ...), T_STATE = T (4 bytes, little-endian)
; Out: PHASE48 = (T * K48 + PH0_48) mod 2^48 (6 bytes, little-endian); phase16 = word at PHASE48+4
; Clobbers AF, BC, DE, HL, IX.  18 MULs; only product bytes 0..5 are kept.
; Method: PHASE48 starts as PH0_48; each T[i]*K[j] (i+j <= 5) is added at byte i+j with carry rippling upward.

        MACRO MULTK ti, kj              ; DE = T[ti] * K[kj]
        ld a,(T_STATE+ti)
        ld d,a
        ld e,(ix+kj)
        mul d,e
        ENDM
        MACRO ADD0                      ; add DE at byte 0, ripple through bytes 1..5
        ld hl,PHASE48
        ld a,(hl) : add a,e : ld (hl),a
        inc hl : ld a,(hl) : adc a,d : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        ENDM
        MACRO ADD1
        ld hl,PHASE48+1
        ld a,(hl) : add a,e : ld (hl),a
        inc hl : ld a,(hl) : adc a,d : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        ENDM
        MACRO ADD2
        ld hl,PHASE48+2
        ld a,(hl) : add a,e : ld (hl),a
        inc hl : ld a,(hl) : adc a,d : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        ENDM
        MACRO ADD3
        ld hl,PHASE48+3
        ld a,(hl) : add a,e : ld (hl),a
        inc hl : ld a,(hl) : adc a,d : ld (hl),a
        inc hl : ld a,(hl) : adc a,0 : ld (hl),a
        ENDM
        MACRO ADD4
        ld hl,PHASE48+4
        ld a,(hl) : add a,e : ld (hl),a
        inc hl : ld a,(hl) : adc a,d : ld (hl),a
        ENDM
        MACRO ADD5                      ; only the low byte of the product reaches byte 5
        ld a,(PHASE48+5) : add a,e : ld (PHASE48+5),a
        ENDM

; ENG_INIT: call once, after MMU_Reset. Maps the engine's data page (ENG_A_PAGE) into slot 6 for good, clears the star cache flag,
; loads the Star Carr site and initialises the clock and calendar module (Engine_Init). Returns A = 0 if all went well. Needs memory_manager.asm (one permanent entry on its restore stack).
; MERGED BUILD: page A is mapped only for the duration of this call and slot 6 is given back (the terrain owns slot 6).
ENG_INIT:
        ld a,6
        ld b,ENG_A_PAGE
        call MMU_MapPage
        or a
        ret nz
        ld (CACHE_OK),a                 ; A = 0 here
        call INIT_SITE
        call Engine_Init                ; clock rate 1/1 and the calendar (30 days x 12 months); A = 0
        jp MMU_RestorePage              ; slot 6 back as it was; returns A = 0

; ---------------------------------------------------------------- ENG_SUN (merged build)
; The Sun's altitude and azimuth at the site, from T_STATE, for the terrain's debug text.
; Out: A = 0 ok (otherwise MMU_MapPage's error and nothing changed); HL = altitude, signed tenths of a degree;
;      DE = azimuth, tenths of a degree 0..3599 (0 = north, 900 = east, clockwise).
; Maps data page A over slot 6 for the call only and gives slot 6 back. Clobbers AF, BC, DE, HL, IX.
ENG_SUN:
        ld a,6
        ld b,ENG_A_PAGE
        call MMU_MapPage
        or a
        ret nz
        ld a,CLK_SOLAR_YEAR
        call MULFRAC
        call PHASE16                    ; HL = Sun longitude
        ld de,0                         ; ecliptic latitude 0
        call STAR_XYZ
        call STAR_ALTAZ                 ; HL = altitude (signed angle16), SG_AZ = azimuth
        call ENG_TENTHS_S
        push hl                         ; altitude, tenths
        ld hl,(SG_AZ)
        call ENG_TENTHS_U
        ld de,3600
        or a
        sbc hl,de
        jr nc,.wrapped                  ; rounded up to 360.0: HL = 0 now
        add hl,de
.wrapped:
        push hl                         ; azimuth, tenths
        call MMU_RestorePage            ; slot 6 back to the terrain
        pop de
        pop hl
        xor a
        ret

; ENG_SOLAR (merged build): local solar minute of day, 0..1439 (720 = solar noon), from T_STATE.
; Needs no data page. Out: HL. Clobbers AF, BC, DE, HL, IX.
ENG_SOLAR:
        call HOUR_ANGLE
        ld c,45
        call MULK_DIVQ                  ; DIVQ = angle16 * 45
        ld de,2048
        call DIV32_16                   ; DIVQ = minutes since solar noon (as SHOW_SUN)
        ld hl,(DIVQ)
        ld de,720
        add hl,de
        ld de,1440
        or a
        sbc hl,de
        ret nc
        add hl,de
        ret

; ENG_SETSITE (merged build): HL = latitude, DE = longitude (signed angle16, 65536 = 360 degrees, north and east positive), as
; SET_SITE. Maps data page A over slot 6 for the call only and gives slot 6 back.
; Out: A = 0 ok (otherwise MMU_MapPage's error and nothing changed). Clobbers AF, BC, DE, HL, IX.
ENG_SETSITE:
        push hl
        push de
        ld a,6
        ld b,ENG_A_PAGE
        call MMU_MapPage
        pop de
        pop hl
        or a
        ret nz
        call SET_SITE
        jp MMU_RestorePage              ; slot 6 back as it was; returns A = 0

; ENG_TENTHS_U: HL = angle16 (unsigned) -> HL = tenths of a degree, rounded: (HL * 225 + 2048) / 4096 (as SHOW_SUN).
ENG_TENTHS_U:
        ld c,225
        call MULK_DIVQ                  ; DIVQ = HL * 225
        ld hl,(DIVQ)
        ld de,2048
        add hl,de
        ld (DIVQ),hl
        jr nc,.nc
        ld hl,DIVQ+2
        inc (hl)
.nc:    ld de,4096
        call DIV32_16                   ; DIVQ = tenths
        ld hl,(DIVQ)
        ret

; ENG_TENTHS_S: HL = signed angle16 -> HL = signed tenths of a degree.
ENG_TENTHS_S:
        bit 7,h
        jr z,ENG_TENTHS_U
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                          ; magnitude
        call ENG_TENTHS_U
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
        ret


MULFRAC:
        ld d,a                          ; record address = CLOCK_TABLE + A*12
        ld e,CLOCK_REC_SIZE
        mul d,e
        ld hl,CLOCK_TABLE
        add hl,de
MULFRAC_P:                              ; entry: HL = record address (K48 6 bytes, PH0_48 6 bytes)
        push hl
        pop ix                          ; IX -> K48 (6 bytes), then PH0_48 (6 bytes)
        ld de,6
        add hl,de                       ; HL -> PH0_48
        ld de,PHASE48
        ld bc,6
        ldir                            ; PHASE48 := PH0_48
        MULTK 0,0
        ADD0
        MULTK 0,1
        ADD1
        MULTK 0,2
        ADD2
        MULTK 0,3
        ADD3
        MULTK 0,4
        ADD4
        MULTK 0,5
        ADD5
        MULTK 1,0
        ADD1
        MULTK 1,1
        ADD2
        MULTK 1,2
        ADD3
        MULTK 1,3
        ADD4
        MULTK 1,4
        ADD5
        MULTK 2,0
        ADD2
        MULTK 2,1
        ADD3
        MULTK 2,2
        ADD4
        MULTK 2,3
        ADD5
        MULTK 3,0
        ADD3
        MULTK 3,1
        ADD4
        MULTK 3,2
        ADD5
        ret

; PHASE16: HL = top 16 bits of PHASE48 (65536 = one cycle)
PHASE16:
        ld hl,(PHASE48+4)
        ret

; ---------------------------------------------------------------- ADDT
; In : DE:HL = signed 32-bit number of minutes to add (DE = high word).  Negative deltas are two's complement.
; Out: T_STATE := T_STATE + DE:HL  (mod 2^32; keeping T inside its range is the caller's job)
ADDT:
        ld a,(T_STATE)   : add a,l : ld (T_STATE),a
        ld a,(T_STATE+1) : adc a,h : ld (T_STATE+1),a
        ld a,(T_STATE+2) : adc a,e : ld (T_STATE+2),a
        ld a,(T_STATE+3) : adc a,d : ld (T_STATE+3),a
        ret

; ---------------------------------------------------------------- SIN16
; SIN16: In HL = phase16 (H = index, L = fraction). Out HL = signed Q15.
; Clobbers AF,BC,DE,HL.
SIN16:
        ld de,SIN_TABLE
; INTERP16: In HL = phase16, DE = table base (257 signed words). Out HL = interpolated value.
INTERP16:
        ld c,l                  ; C = frac
        ld l,h
        ld h,0
        add hl,hl
        add hl,de
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl                  ; DE = s0
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a                  ; HL = s1
INTERP_D:                       ; entry: DE = s0, HL = s1, C = frac
        push de
        or a
        sbc hl,de               ; HL = d = s1-s0
        ld b,h                  ; B = dH
        ld d,l
        ld e,c
        mul d,e                 ; DE = dL*frac
        ld l,d
        ld h,0
        push hl                 ; hi(dL*frac)
        ld d,b
        ld e,c
        mul d,e                 ; DE = dH*frac (unsigned)
        pop hl
        add hl,de               ; HL = P
        bit 7,b
        jr z,.pos
        ld a,h
        sub c
        ld h,a                  ; d<0: P - frac*256
.pos:   pop de                  ; s0
        add hl,de
        ret

; ---------------------------------------------------------------- DECL16
; DECL16: In HL = solar-year phase16. Out HL = Sun declination, signed angle16 (interpolated DECL_TABLE).
; Clobbers AF,BC,DE,HL.
DECL16:
        ld de,DECL_TABLE
        jp INTERP16
HOUR_ANGLE:
        ld hl,(T_STATE)
        ld (DIVQ),hl
        ld hl,(T_STATE+2)
        ld (DIVQ+2),hl
        ld de,1440
        call DIV32_16           ; HL = T mod 1440
        ld de,1312
        add hl,de
        ld de,1440
        or a
        sbc hl,de
        jr nc,.ok
        add hl,de               ; HL = r = (T-2^31) mod 1440
.ok:    ld de,(V_HAOFF+2)
        add hl,de
        ld (DIVQ+2),hl
        ld hl,(V_HAOFF)
        ld (DIVQ),hl            ; DIVQ = r*65536 + HA_OFF
        ld de,1440
        call DIV32_16
        ld hl,(DIVQ)            ; low word = angle16 (wraps at 65536)
        ret

; ---------------------------------------------------------------- COS16
; COS16: In HL = phase16. Out HL = signed Q15 = SIN16(phase + 16384). Clobbers AF,BC,DE,HL.
COS16:
        ld de,16384
        add hl,de
        jp SIN16

; ---------------------------------------------------------------- MULQ15
; MULQ15: In HL = a, DE = b (signed Q15). Out HL = floor(a*b / 32768), signed Q15.
; Four Z80N MULs + sign correction. Clobbers AF,BC,DE,HL.
MULQ15:
        ld (M_A),hl
        ld (M_B),de
        ld b,h
        ld c,l                  ; BC = a (B=aH, C=aL)
        ld h,d
        ld l,e                  ; HL = b (H=bH, L=bL)
        ld d,c
        ld e,l
        mul d,e
        push de                 ; t0 = aL*bL
        ld d,c
        ld e,h
        mul d,e
        push de                 ; t1 = aL*bH
        ld d,b
        ld e,l
        mul d,e
        push de                 ; t2 = aH*bL
        ld d,b
        ld e,h
        mul d,e                 ; DE = t3 = aH*bH = Phi so far
        pop hl                  ; t2
        pop bc                  ; t1
        add hl,bc               ; s = t1+t2
        jr nc,.n1
        inc d                   ; carry = 2^24 -> Phi += 256
.n1:    pop bc                  ; BC = t0 = Plo so far
        ld a,b
        add a,l                 ; Plo high byte += sL
        ld b,a
        ld a,e
        adc a,h                 ; Phi += sH + carry
        ld e,a
        ld a,d
        adc a,0
        ld d,a                  ; DE = Phi (unsigned product bits 16..31)
        ld a,b
        rlca
        and 1
        ld c,a                  ; C = product bit 15
        ld hl,(M_B)
        bit 7,h
        jr z,.nb
        ex de,hl
        ld de,(M_A)
        or a
        sbc hl,de               ; b<0: Phi -= a
        ex de,hl
.nb:    ld hl,(M_A)
        bit 7,h
        jr z,.na
        ex de,hl
        ld de,(M_B)
        or a
        sbc hl,de               ; a<0: Phi -= b
        ex de,hl
.na:    ex de,hl
        add hl,hl
        ld a,l
        or c
        ld l,a                  ; result = bits 15..30 of the signed product
        ret

; ---------------------------------------------------------------- SINALT
; SINALT: sin(altitude) of the model Sun at Star Carr, from T_STATE. Out HL = signed Q15.
; sin(alt) = sin(lat)*sin(dec) + cos(lat)*cos(dec)*cos(H). Clobbers everything except IY.
SINALT:
        ld a,CLK_SOLAR_YEAR
        call MULFRAC
        call PHASE16
        call DECL16             ; HL = dec (angle16)
        push hl
        call SIN16
        ex de,hl
        ld hl,(V_SINLAT)
        call MULQ15             ; HL = sin(lat)*sin(dec)
        ex (sp),hl              ; stack = term1, HL = dec
        call COS16
        ex de,hl
        ld hl,(V_COSLAT)
        call MULQ15             ; HL = cos(lat)*cos(dec)
        push hl
        call HOUR_ANGLE
        call COS16
        ex de,hl
        pop hl
        call MULQ15             ; HL = term2
        pop de                  ; term1
        add hl,de
        ret

; ---------------------------------------------------------------- ASIN16
; ASIN16: In HL = signed Q15 value. Out HL = arcsin as signed angle16 (65536 = 360 deg, +-16384 = +-90 deg).
; Finds the table interval of |s| in SIN_TABLE[0..64], then divides for the fraction (inverse of SIN16).
; Magnitude is floored, so the sign is symmetric. Error vs true arcsin <= 2 units (0.011 deg) up to 60 deg.
; Clobbers AF,BC,DE,HL,IX.
ASIN16:
        ld c,0
        bit 7,h
        jr z,.pos
        ld c,1
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                  ; HL = -s
        bit 7,h
        jr z,.pos
        ld hl,32767             ; s was -32768
.pos:   ld ix,SIN_TABLE+2
        ld b,0
.lp:    ld a,l
        sub (ix+0)
        ld a,h
        sbc a,(ix+1)
        jr c,.found             ; |s| < t[b+1]
        inc b
        inc ix
        inc ix
        ld a,b
        cp 63
        jr c,.lp                ; b = 63 ends the search
.found: ld e,(ix-2)
        ld d,(ix-1)             ; DE = t[b]
        or a
        sbc hl,de               ; HL = |s| - t[b]
        xor a
        ld (DIVQ),a
        ld a,l
        ld (DIVQ+1),a
        ld a,h
        ld (DIVQ+2),a
        xor a
        ld (DIVQ+3),a           ; DIVQ = (|s|-t[b]) * 256
        ld l,(ix+0)
        ld h,(ix+1)
        or a
        sbc hl,de
        ex de,hl                ; DE = t[b+1] - t[b]
        push bc
        call DIV32_16           ; DIVQ = fraction (0..256)
        pop bc
        ld hl,(DIVQ)
        ld a,h
        add a,b
        ld h,a                  ; HL = b*256 + fraction
        bit 0,c
        ret z
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
        ret

; ---------------------------------------------------------------- SHOW_SUN
; MULK_DIVQ: In HL = 16-bit value, C = multiplier. Out DIVQ = HL*C (32-bit). Clobbers AF,B,DE,HL.
MULK_DIVQ:
        ld b,h
        ld d,l
        ld e,c
        mul d,e
        push de                 ; L*C
        ld d,b
        ld e,c
        mul d,e                 ; DE = H*C
        pop hl
        ld a,h
        add a,e
        ld h,a
        ld a,d
        adc a,0
        ld d,a
        ld (DIVQ),hl
        ld a,d
        ld (DIVQ+2),a
        xor a
        ld (DIVQ+3),a
        ret

; ---------------------------------------------------------------- MOON_ILLUM
; MOON_ILLUM: from T_STATE. Out A = illuminated eighths of the Moon (0 = new, 8 = full):
; MOON_ILLUM8_TABLE[ high byte of the synodic phase16 ]. Clobbers AF,BC,DE,HL,IX.
MOON_ILLUM:
        ld a,CLK_SYNODIC
        call MULFRAC
        call PHASE16
        ld l,h
        ld h,0
        ld de,MOON_ILLUM8_TABLE
        add hl,de
        ld a,(hl)
        ret

; ---------------------------------------------------------------- MOON_EQC
; MOON_EQC: from T_STATE. Out HL = MOON_C16 * sin(2*pi*a), signed angle16, a = anomalistic phase.
; Clobbers AF,BC,DE,HL,IX.
MOON_EQC:
        ld a,CLK_ANOMALISTIC
        call MULFRAC
        call PHASE16
        call SIN16
        ex de,hl
        ld hl,MOON_C16
        jp MULQ15

; ---------------------------------------------------------------- MOON_LON
; MOON_LON: from T_STATE. Out HL = Moon longitude angle16 = solar-year phase16 (Sun longitude)
; + synodic phase16 + MOON_EQC, mod 65536. Clobbers AF,BC,DE,HL,IX.
MOON_LON:
        ld a,CLK_SOLAR_YEAR
        call MULFRAC
        call PHASE16
        push hl
        ld a,CLK_SYNODIC
        call MULFRAC
        call PHASE16
        pop de
        add hl,de
        push hl
        call MOON_EQC
        pop de
        add hl,de
        ret

; ---------------------------------------------------------------- MOON_LAT
; MOON_LAT: from T_STATE. Out HL = Moon latitude, signed angle16 = asin(sin(incl) * sin(u)), u = eclipse-year phase + synodic phase + MOON_EQC.
; u = eclipse-year phase16 + synodic phase16; sin(beta) = MOON_SININCL_Q15 * sin(u); beta = ASIN16.
; Clobbers AF,BC,DE,HL,IX.
MOON_LAT:
        ld a,CLK_ECLIPSE_YEAR
        call MULFRAC
        call PHASE16
        push hl
        ld a,CLK_SYNODIC
        call MULFRAC
        call PHASE16
        pop de
        add hl,de               ; eclipse-year phase + synodic phase (the Moon's mean argument of latitude)
        push hl
        call MOON_EQC           ; the Moon's true longitude includes the equation of centre, so the argument of latitude does too
        pop de
        add hl,de               ; u = mean argument of latitude + equation of centre
        call SIN16
        ex de,hl
        ld hl,MOON_SININCL_Q15
        call MULQ15
        jp ASIN16

; ---------------------------------------------------------------- LUN_PHASE
; Lunation phases for lunation number k (k = +-|k|, |k| <= 65535; T spans about +-50,500 lunations):
; ACC (5 bytes, 40-bit fraction of a cycle) = (+-|k| * STEP_40 + PH0_40) mod 2^40.
; LUN_PHASE: In HL = |k|, B = sign (0 = k >= 0, 1 = k < 0), DE -> STEP_40, IX -> PH0_40.
;            Out ACC, HL = top 16 bits (phase16). Clobbers AF,BC,DE,HL,IX.
LUN_PHASE:
        push bc
        ld (L_P),ix
        call MUL16X40
        pop bc
        bit 0,b
        jr z,.nn
        ld hl,ACC
        ld b,5
        xor a                   ; carry = 0
.ng:    ld a,0
        sbc a,(hl)
        ld (hl),a
        inc hl
        djnz .ng                ; ACC = -ACC mod 2^40
.nn:    ld hl,ACC
        ld de,(L_P)
        ld b,5
        or a
.ad:    ld a,(de)
        adc a,(hl)
        ld (hl),a
        inc hl
        inc de
        djnz .ad
        ld hl,(ACC+3)
        ret

; MUL16X40: In HL = |k|, DE -> 5-byte STEP. Out ACC = |k| * STEP mod 2^40 (9 Z80N MULs in two rows).
MUL16X40:
        ld (L_K),hl
        ld (L_S),de
        ld hl,ACC
        ld de,ACC+1
        ld bc,4
        ld (hl),0
        ldir
        ld a,(L_K)
        ld c,a
        ld hl,ACC
        ld b,5
        ld ix,(L_S)
        call LP_ROW
        ld a,(L_K+1)
        ld c,a
        ld hl,ACC+1
        ld b,4
        ld ix,(L_S)
        jp LP_ROW
; LP_ROW: C = multiplier byte, HL -> ACC position, B = terms, IX -> STEP byte 0. Adds C*STEP[j] at ACC+pos+j.
LP_ROW:
.j:     ld d,c
        ld e,(ix+0)
        mul d,e
        push bc
        push hl
        call LP_ADD
        pop hl
        pop bc
        inc hl
        inc ix
        djnz .j
        ret
; LP_ADD: HL -> ACC byte, DE = 16-bit value, B = ACC bytes left (>= 1). Adds with carry, drops overflow past ACC+4.
LP_ADD:
        ld a,(hl)
        add a,e
        ld (hl),a
        dec b
        ret z
        inc hl
        ld a,(hl)
        adc a,d
        ld (hl),a
        dec b
        ret z
.p:     inc hl
        ld a,(hl)
        adc a,0
        ld (hl),a
        djnz .p
        ret

; LUN_X: In HL = eclipse-year phase16. Out HL = x16 = min(q, 1-q), q = frac(2 * phase). Clobbers AF,HL.
LUN_X:
        add hl,hl
        bit 7,h
        ret z
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
        ret

; ---------------------------------------------------------------- SOLAR_CLASS
; SOLAR_CLASS: classify the New Moon of a lunation (v7 section 10, mean time).
; In HL = eclipse-year phase16, DE = anomaly phase16 (a = 0 at perigee), both from LUN_PHASE.
; x = min(q, 1-q), q = frac(2 * eclipse phase). Out A: 0 = none (x > X_OUTER16), 1 = partial (x > X_CENTRAL16),
; 2 = annular, 3 = total (central: d = min(a, 1-a) <= ANOM_TOTAL16 = a quarter cycle, Set B). Clobbers AF,BC,DE,HL.
; The non-central band (axis misses, umbra clips the globe) is not separated: it falls in 1 = partial.
SOLAR_CLASS:
        push de                 ; anomaly
        call LUN_X              ; HL = x
        ld b,h
        ld c,l
        ld hl,X_OUTER16
        or a
        sbc hl,bc
        jr nc,.in
        pop de
        xor a
        ret
.in:    ld hl,X_CENTRAL16
        or a
        sbc hl,bc
        jr nc,.cen
        pop de
        ld a,1
        ret
.cen:   pop hl                  ; anomaly
        bit 7,h
        jr z,.p
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                  ; d = 65536 - a
.p:     ex de,hl
        ld hl,ANOM_TOTAL16
        or a
        sbc hl,de
        ld a,3
        ret nc
        ld a,2
        ret

; ---------------------------------------------------------------- CYCLES
; CYCLES: whole cycles of a clock since T = 0: CYC (3 bytes, little-endian) = floor((T*K48 + PH0_48) / 2^48) mod 2^24.
; In A = clock index (CLK_*), T_STATE. Full 32x48-bit product (24 Z80N MULs) in CY_ACC (9 bytes), PH0 added, bytes 6..8 kept.
; Synodic: 101,001 at T = 2^32-1, so 3 bytes are needed. Clobbers AF,BC,DE,HL,IX.
CYCLES:
        ld d,a
        ld e,CLOCK_REC_SIZE
        mul d,e
        ld hl,CLOCK_TABLE
        add hl,de
        ld (CY_K),hl
        ld hl,CY_ACC
        ld de,CY_ACC+1
        ld bc,8
        ld (hl),0
        ldir
        xor a
        ld (CY_I),a
.row:   ld a,(CY_I)
        ld e,a
        ld d,0
        ld hl,T_STATE
        add hl,de
        ld c,(hl)               ; C = byte i of T
        ld hl,CY_ACC
        add hl,de               ; HL -> CY_ACC[i]
        ld a,9
        sub e                   ; A = bytes left from position i
        ld ix,(CY_K)
        call CY_ROW
        ld hl,CY_I
        inc (hl)
        ld a,(hl)
        cp 4
        jr nz,.row
        ld hl,(CY_K)
        ld de,6
        add hl,de
        ex de,hl                ; DE -> PH0_48
        ld hl,CY_ACC
        ld b,6
        or a
.ad:    ld a,(de)
        adc a,(hl)
        ld (hl),a
        inc hl
        inc de
        djnz .ad
        ld b,3
.pc:    ld a,(hl)
        adc a,0
        ld (hl),a
        inc hl
        djnz .pc                ; carry runs up through bytes 6..8
        ret
; CY_ROW: C = multiplier byte, HL -> CY_ACC position, IX -> K48 byte 0, A = ACC bytes left. Six terms.
CY_ROW:
        ld (CY_B),a
        ld a,6
        ld (CY_N),a
.j:     ld d,c
        ld e,(ix+0)
        mul d,e
        push hl
        ld a,(CY_B)
        ld b,a
        call LP_ADD
        pop hl
        inc hl
        inc ix
        ld a,(CY_B)
        dec a
        ld (CY_B),a
        ld a,(CY_N)
        dec a
        ld (CY_N),a
        jr nz,.j
        ret
LUNATION_K:
        ld a,CLK_SYNODIC
        call CYCLES
        ld hl,(CYC)
        ld a,(CYC+2)
        ld de,LUN_N0
        or a
        sbc hl,de
        sbc a,0                 ; A:HL = k, 24-bit signed (A = 0 or $FF)
        ld b,0
        or a
        ret z
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
        ld b,1
        ret

; ---------------------------------------------------------------- NEXT_ECLIPSE
; NEXT_ECLIPSE: first solar eclipse (SOLAR_CLASS <> 0) among the New Moons after T (k = LUNATION_K + 1 upwards).
; In T_STATE. Out B = sign of k, HL = |k|, A = class (1 partial, 2 annular, 3 total); A = 0 if none in 8 steps.
; Over the whole T range the longest gap between eclipses is 6 lunations (Python), so 8 steps is enough.
; Clobbers AF,BC,DE,HL,IX.
NEXT_ECLIPSE:
        call LUNATION_K
        ld a,b
        ld (NE_S),a
        ld (NE_K),hl
        ld a,8
        ld (NE_N),a
.lp:    call NE_INC
        call NE_CLASS
        or a
        jr nz,.found
        ld hl,NE_N
        dec (hl)
        jr nz,.lp
        xor a
        ret
.found: ld c,a
        ld a,(NE_S)
        ld b,a
        ld hl,(NE_K)
        ld a,c
        ret
; NE_INC: k := k + 1 in sign-and-magnitude form.
NE_INC:
        ld a,(NE_S)
        or a
        ld hl,(NE_K)
        jr nz,.neg
        inc hl
        ld (NE_K),hl
        ret
.neg:   dec hl
        ld (NE_K),hl
        ld a,h
        or l
        ret nz
        xor a
        ld (NE_S),a             ; k reached 0
        ret
; NE_CLASS: A = SOLAR_CLASS for lunation (NE_S, NE_K).
NE_CLASS:
        ld a,(NE_S)
        ld b,a
        ld hl,(NE_K)
        ld de,LUN_ECL_STEP_40
        ld ix,LUN0_ECL_PHASE_40
        call LUN_PHASE
        push hl
        ld a,(NE_S)
        ld b,a
        ld hl,(NE_K)
        ld de,LUN_ANOM_STEP_40
        ld ix,LUN0_ANOM_PHASE_40
        call LUN_PHASE
        ex de,hl
        pop hl
        jp SOLAR_CLASS

; ---------------------------------------------------------------- NM_MEAN
; NM_MEAN: minute T of the mean New Moon of lunation k (the crossing of synodic cycle LUN_N0 + k).
; T(k) = floor( (T_ANCHOR + LUN0_OFFSET + k * P) ), P = synodic period in minutes, held in Q24 as NM_P = round(2^72 / K48)
; (42524.07571589947 min). The product |k| * NM_P (9 Z80N MULs through CY_ROW) is added to / taken from NM_BASE.
; In B = sign of k, HL = |k|. Out DE:HL = T, 32-bit minutes (wraps like T_STATE; k = -50501 falls before T = 0).
; Python: fixed-point vs exact crossing differ by under 0.001 min over all k. Clobbers AF,BC,DE,HL,IX.
NM_MEAN:
        push bc
        ld (NM_K),hl
        ld hl,CY_ACC
        ld de,CY_ACC+1
        ld bc,8
        ld (hl),0
        ldir
        ld a,(NM_K)
        ld c,a
        ld hl,CY_ACC
        ld a,9
        ld ix,NM_P
        call CY_ROW
        ld a,(NM_K+1)
        ld c,a
        ld hl,CY_ACC+1
        ld a,8
        ld ix,NM_P
        call CY_ROW
        pop bc
        ld hl,NM_BASE
        ld de,CY_ACC
        bit 0,b
        jr nz,.sub
        ld b,7
        or a
.a:     ld a,(de)
        adc a,(hl)
        ld (de),a
        inc hl
        inc de
        djnz .a
        jr .done
.sub:   ld b,7
        ex de,hl                ; HL -> CY_ACC, DE -> NM_BASE
        or a
.s:     ld a,(de)
        sbc a,(hl)
        ld (hl),a
        inc hl
        inc de
        djnz .s                 ; CY_ACC = NM_BASE - k product
.done:  ld hl,(CY_ACC+3)
        ld de,(CY_ACC+5)
        ret
NM_P:    DB 30,98,19,28,166,0
NM_BASE: DB 0,LUN0_OFFSET_MIN_FRAC16&255,LUN0_OFFSET_MIN_FRAC16>>8,LUN0_OFFSET_MIN_INT&255,LUN0_OFFSET_MIN_INT>>8,0,$80

; ---------------------------------------------------------------- TRUE_CONJ
; TRUE_CONJ: minute T of the true conjunction of lunation k (v7 section 10, two passes).
; shift(T) = -(MOON_EQC at T) * P / 65536 minutes, i.e. -C sin(2 pi a) / (Moon's rate relative to the Sun), with P the synodic
; period; as MULQ15 this is -MULQ15(EQC, 21262), 21262 = P / 2 = 42524.04 / 2. (v7's 0.5079 deg/h gives the same to 0.01%.)
; T1 = T_mean + shift(T_mean); T_true = T_mean + shift(T1). T_STATE is saved and restored.
; In B = sign of k, HL = |k|. Out DE:HL = T_true (32-bit minutes). Clobbers AF,BC,DE,HL,IX.
TRUE_CONJ:
        call NM_MEAN
        ld (TC_TM),hl
        ld (TC_TM+2),de
        ld hl,T_STATE
        ld de,TC_SV
        ld bc,4
        ldir                    ; save T_STATE
        call TC_AT_TM
        call TC_SHIFT           ; HL = shift at T_mean
        call TC_APPLY           ; T_STATE = T1
        call TC_SHIFT           ; HL = shift at T1
        call TC_APPLY           ; T_STATE = T_true
        ld hl,(T_STATE)
        ld de,(T_STATE+2)
        push de
        push hl
        ld hl,TC_SV
        ld de,T_STATE
        ld bc,4
        ldir                    ; restore T_STATE
        pop hl
        pop de
        ret
TC_AT_TM:
        ld hl,TC_TM
        ld de,T_STATE
        ld bc,4
        ldir
        ret
; TC_SHIFT: HL = signed minutes to add to T_mean, from the anomaly at T_STATE.
TC_SHIFT:
        call MOON_EQC
        ld de,21262
        call MULQ15
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
        ret
; TC_APPLY: T_STATE := T_mean + HL (signed 16-bit minutes).
TC_APPLY:
        push hl
        call TC_AT_TM
        pop hl
        ld de,0
        bit 7,h
        jr z,.p
        dec de
.p:     jp ADDT
PREC_SHIFT:
        ld a,CLK_PRECESSION
        call MULFRAC
        ld hl,(PHASE48+4)
        ld de,PREC_ANCHOR16
        or a
        sbc hl,de
        ret

; ---------------------------------------------------------------- M5 step 1: planet mean longitude
; PLANET_LON: A = planet index (0 Mercury .. 4 Saturn) in. HL = mean longitude L (angle16) out.
; Inner (Mercury, Venus): L = Sun + $8000 + phase.  Outer: L = Sun - phase.  Sun = solar-year phase16.
PLANET_LON:
        ld (PL_IDX),a
        ld d,a
        ld e,PLANET_REC_SIZE
        mul d,e
        ld hl,PLANET_TABLE
        add hl,de
        call MULFRAC_P
        ld hl,(PHASE48+4)
        ld (PL_PH),hl                   ; planet synodic phase16
        xor a                           ; CLK_SOLAR_YEAR
        call MULFRAC
        ld hl,(PHASE48+4)               ; Sun
        ld de,(PL_PH)
        ld a,(PL_IDX)
        cp PLN_MARS
        jr nc,.outer
        add hl,de
        ld de,$8000
        add hl,de
        ret
.outer: or a
        sbc hl,de
        ret

; ---------------------------------------------------------------- M5 step 2: planet true heliocentric longitude and r/a
; INTERP4: HL = address of a 4-byte Kepler entry word (s0), C = frac. s1 is at +4. HL = interpolated word. Keeps C.
INTERP4:
        ld e,(hl)
        inc hl
        ld d,(hl)
        inc hl
        inc hl
        inc hl
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a
        jp INTERP_D

; PLANET_KEP: A = planet index in. HL = true heliocentric longitude (angle16) = L + equation of centre.
; PK_RA = r/a (Q14). M = L - VARPI.
PLANET_KEP:
        call PLANET_LON
        ld (PK_L),hl
        ld a,(PL_IDX)
        ld d,a
        ld e,PLANET_REC_SIZE
        mul d,e
        ld hl,PLANET_TABLE+12
        add hl,de
        ld e,(hl)
        inc hl
        ld d,(hl)                       ; DE = VARPI (stored at the anchor)
        push de
        call PREC_SHIFT                 ; HL = precession since the anchor
        pop de
        add hl,de
        ex de,hl                        ; DE = VARPI in the equinox frame now
        ld hl,(PK_L)
        or a
        sbc hl,de                       ; HL = M
        ld c,l                          ; frac
        ld b,h                          ; table index
        ld a,(PL_IDX)
        add a,a
        ld e,a
        ld d,0
        ld hl,KEPLER_POINTERS
        add hl,de
        ld e,(hl)
        inc hl
        ld d,(hl)                       ; DE = table base
        ld l,b
        ld h,0
        add hl,hl
        add hl,hl
        add hl,de                       ; HL = entry address
        ld (PK_P),hl
        push bc                         ; C = frac
        ld a,6                          ; KEPLER_POINTERS is read (page A); now map the Kepler tables (ENG_B_PAGE) over slot 6
        ld b,ENG_B_PAGE                 ; for the two INTERP4 calls
        call MMU_MapPage
        pop bc
        ld hl,(PK_P)
        call INTERP4                    ; equation of centre
        ld de,(PK_L)
        add hl,de
        push hl                         ; true longitude
        ld hl,(PK_P)
        inc hl
        inc hl
        call INTERP4                    ; r/a
        ld (PK_RA),hl
        call MMU_RestorePage            ; slot 6 back to ENG_A_PAGE
        pop hl
        ret

; ---------------------------------------------------------------- M5 step 3: planet geocentric longitude
; ATAN2_16: HL = Y, DE = X (signed words, |value| < 32768). HL = angle16 (0 = +X axis, 65536 = 360 deg, counter-clockwise).
ATAN2_16:
        ld (AT_Y),hl
        ld (AT_X),de
        ex de,hl                        ; HL = X
        bit 7,h
        jr z,.xp
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
.xp:    ld (AT_AX),hl
        ld hl,(AT_Y)
        bit 7,h
        jr z,.yp
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
.yp:    ld (AT_AY),hl
        ld de,(AT_AX)
        ld a,h
        or l
        or d
        or e
        jr nz,.nz
        ld h,a
        ld l,a
        ret                             ; both zero: angle 0
.nz:    or a
        sbc hl,de                       ; AY - AX
        ld hl,(AT_AX)
        ld de,(AT_AY)
        jr nc,.ylt                      ; AY >= AX: swap case below; AY < AX falls through
        xor a
        ld (AT_F),a
        ex de,hl                        ; HL = AY (min), DE = AX (max)
        jr .div
.ylt:   ld a,1                          ; AX <= AY: min = AX, max = AY, swap
        ld (AT_F),a
.div:   ld (DIVQ+2),hl                  ; DIVQ = min * 65536
        ld hl,0
        ld (DIVQ),hl
        call DIV32_16
        ld hl,(DIVQ+2)
        ld a,h
        or l
        ld hl,(DIVQ)
        jr z,.q
        ld hl,$FFFF                     ; quotient 65536 (min = max): clamp
.q:     ld de,ATAN_TABLE
        call INTERP16                   ; HL = atan(min/max)
        ld a,(AT_F)
        or a
        jr z,.ns
        ex de,hl
        ld hl,16384
        or a
        sbc hl,de                       ; 90 deg - t
.ns:    ld a,(AT_X+1)
        bit 7,a
        jr z,.xpos
        ex de,hl
        ld hl,32768
        or a
        sbc hl,de                       ; X < 0: 180 deg - t
.xpos:  ld a,(AT_Y+1)
        bit 7,a
        ret z
        ex de,hl
        ld hl,0
        or a
        sbc hl,de                       ; Y < 0: -t
        ret

; GEO_LON: A = planet index in. HL = geocentric ecliptic longitude (angle16).  Geocentric vector = planet - Earth
; = r*(cos lam, sin lam) + (cos S, sin S), S = Sun longitude. Components in Q11 (r in AU * 2048). Leaves PG_X, PG_Y.
GEO_LON:
        call PLANET_KEP
        ld (PG_LAM),hl
        ld a,(PL_IDX)
        ld d,a
        ld e,PLANET_REC_SIZE
        mul d,e
        ld hl,PLANET_TABLE+18
        add hl,de
        ld e,(hl)
        inc hl
        ld d,(hl)                       ; DE = a (Q12, unsigned)
        ld hl,(PK_RA)
        push hl
        ex de,hl                        ; HL = a, DE = r/a
        call MULQ15                     ; signed(a) * r/a / 32768
        pop de
        ld a,(M_A+1)
        bit 7,a
        jr z,.apos
        add hl,de                       ; a >= 32768: add 2 * r/a
        add hl,de
.apos:  ld (PG_R),hl                    ; r, Q11
        xor a                           ; CLK_SOLAR_YEAR
        call MULFRAC
        ld hl,(PHASE48+4)
        ld (PG_S),hl
        ld hl,(PG_LAM)
        call COS16
        ex de,hl
        ld hl,(PG_R)
        call MULQ15
        push hl
        ld hl,(PG_S)
        call COS16
        sra h
        rr l
        sra h
        rr l
        sra h
        rr l
        sra h
        rr l
        pop de
        add hl,de
        ld (PG_X),hl
        ld hl,(PG_LAM)
        call SIN16
        ex de,hl
        ld hl,(PG_R)
        call MULQ15
        push hl
        ld hl,(PG_S)
        call SIN16
        sra h
        rr l
        sra h
        rr l
        sra h
        rr l
        sra h
        rr l
        pop de
        add hl,de
        ld (PG_Y),hl
        ld de,(PG_X)
        jp ATAN2_16

; ---------------------------------------------------------------- M5 step 4: planet latitude and display
; GEO_LAT: A = planet index in. HL = geocentric latitude (signed angle16). PG_TH = geocentric longitude.
; z = r * sin(i) * sin(lam - node);  d = X cos(th) + Y sin(th);  latitude = atan2(z, d).
GEO_LAT:
        call GEO_LON
        ld (PG_TH),hl
        call COS16
        ex de,hl
        ld hl,(PG_X)
        call MULQ15
        ld (PG_D),hl
        ld hl,(PG_TH)
        call SIN16
        ex de,hl
        ld hl,(PG_Y)
        call MULQ15
        ld de,(PG_D)
        add hl,de
        ld (PG_D),hl                    ; d, Q11
        ld a,(PL_IDX)
        ld d,a
        ld e,PLANET_REC_SIZE
        mul d,e
        ld hl,PLANET_TABLE+14
        add hl,de
        ld c,(hl)
        inc hl
        ld b,(hl)
        inc hl
        ld (PG_INC),bc
        ld e,(hl)
        inc hl
        ld d,(hl)                       ; DE = node (stored at the anchor)
        push de
        call PREC_SHIFT
        pop de
        add hl,de
        ex de,hl                        ; DE = node in the equinox frame now
        ld hl,(PG_LAM)
        or a
        sbc hl,de
        call SIN16                      ; sin(lam - node)
        push hl
        ld hl,(PG_INC)
        call SIN16                      ; sin(i)
        pop de
        call MULQ15                     ; sin(latitude of the planet)
        ex de,hl
        ld hl,(PG_R)
        call MULQ15                     ; z, Q11
        ld de,(PG_D)
        jp ATAN2_16

; ---------------------------------------------------------------- sky step 1: star position as X, Y, Z
; STAR_XYZ: HL = ecliptic longitude (angle16), DE = ecliptic latitude (signed angle16), both at the current epoch
; (the caller adds PREC_SHIFT to a catalogue longitude). Out: SK_X, SK_Y, SK_Z (signed Q15), equatorial frame, exact
; 5-12-13 tilt: X = cb cl; Y = cos(e) cb sl - sin(e) sb; Z = sin(e) cb sl + cos(e) sb.
STAR_XYZ:
        ld (SK_L),hl
        ld (SK_B),de
        ex de,hl
        call SIN16
        ld (SK_SB),hl
        ld hl,(SK_B)
        call COS16
        ld (SK_CB),hl
        ld hl,(SK_L)
        call COS16
        ex de,hl
        ld hl,(SK_CB)
        call MULQ15
        ld (SK_X),hl
        ld hl,(SK_L)
        call SIN16
        ex de,hl
        ld hl,(SK_CB)
        call MULQ15                     ; cb * sl
        ld (SK_BB),hl
        ld de,COS_TILT_Q15
        call MULQ15
        push hl
        ld hl,(SK_SB)
        ld de,SIN_TILT_Q15
        call MULQ15
        ex de,hl
        pop hl
        or a
        sbc hl,de
        ld (SK_Y),hl
        ld hl,(SK_BB)
        ld de,SIN_TILT_Q15
        call MULQ15
        push hl
        ld hl,(SK_SB)
        ld de,COS_TILT_Q15
        call MULQ15
        pop de
        add hl,de
        ld (SK_Z),hl
        ret

; ---------------------------------------------------------------- sky step 2: altitude and azimuth at Star Carr
; STAR_ALTAZ: In SK_X, SK_Y, SK_Z (from STAR_XYZ) and T_STATE. Out HL = SG_ALT = altitude (signed angle16),
; SG_AZ = azimuth (angle16, 0 = north, clockwise: 16384 = east). Local sidereal angle = sidereal phase + SITE_LON16.
; U = X cos(th) + Y sin(th); east = Y cos(th) - X sin(th); north = cos(lat) Z - sin(lat) U; up = sin(lat) Z + cos(lat) U.
STAR_ALTAZ:
        call STAR_SIDEREAL
        call STAR_ALTAZ_U
        jp STAR_ALTAZ_C
; STAR_SIDEREAL: SG_C, SG_S = cos and sin of the local sidereal angle for T_STATE (once per redraw).
STAR_SIDEREAL:
        ld a,CLK_SIDEREAL_DAY
        call MULFRAC
        ld hl,(PHASE48+4)
        ld de,(V_LON)
        add hl,de
        ld (SG_TH),hl
        call COS16
        ld (SG_C),hl
        ld hl,(SG_TH)
        call SIN16
        ld (SG_S),hl
        ret
; STAR_ALTAZ_U: SK_X, SK_Y, SK_Z and SG_C, SG_S in. HL = up (signed Q15, negative = below the horizon); SG_U, SG_UP set.
STAR_ALTAZ_U:
        ld hl,(SK_X)
        ld de,(SG_C)
        call MULQ15
        push hl
        ld hl,(SK_Y)
        ld de,(SG_S)
        call MULQ15
        pop de
        add hl,de
        ld (SG_U),hl
        ld hl,(SK_Z)
        ld de,(V_SINLAT)
        call MULQ15
        push hl
        ld hl,(SG_U)
        ld de,(V_COSLAT)
        call MULQ15
        pop de
        add hl,de                       ; up
        ld (SG_UP),hl
        ret
; STAR_ALTAZ_EN: after STAR_ALTAZ_U. Out SG_E (east) and SG_N (north), signed Q15.
STAR_ALTAZ_EN:
        ld hl,(SK_Y)
        ld de,(SG_C)
        call MULQ15
        push hl
        ld hl,(SK_X)
        ld de,(SG_S)
        call MULQ15
        ex de,hl
        pop hl
        or a
        sbc hl,de
        ld (SG_E),hl                    ; east
        ld hl,(SK_Z)
        ld de,(V_COSLAT)
        call MULQ15
        push hl
        ld hl,(SG_U)
        ld de,(V_SINLAT)
        call MULQ15
        ex de,hl
        pop hl
        or a
        sbc hl,de
        ld (SG_N),hl                    ; north
        ret
; STAR_ALTAZ_C: after STAR_ALTAZ_U. Out HL = altitude (signed angle16), SG_AZ = azimuth.
STAR_ALTAZ_C:
        call STAR_ALTAZ_EN
        ld hl,(SG_UP)
        call ASIN16
        ld (SG_ALT),hl
        ld hl,(SG_E)
        ld de,(SG_N)
        call ATAN2_16
        ld (SG_AZ),hl
        ld hl,(SG_ALT)
        ret

; ---------------------------------------------------------------- rising and setting azimuth
; RISE_SET_AZ: In SK_Z (signed Q15, from STAR_XYZ) = sin(declination). Geometric horizon (altitude 0): no refraction,
; no disc radius. cos(rise azimuth) = sin(dec) / cos(latitude); azimuth 0 = north, 16384 = east (as SG_AZ).
; Out: A = flag (0 ok, 1 never rises, 2 circumpolar), HL = rising azimuth. RS_FLAG (word), RS_RISE, RS_SET hold the
; same three values; RS_SET = 65536 - rise. With a flag both azimuths are 0. Clobbers AF, BC, DE, HL, IX, DIVQ.
RISE_SET_AZ:
        ld hl,(SK_Z)
        ld c,0                          ; C = 1 if sin(dec) is negative
        bit 7,h
        jr z,.pos
        ld c,1
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                          ; HL = |Z| (read as unsigned, so 32768 is allowed)
.pos:   xor a
        ld (DIVQ),a
        srl h
        rr l
        rra                             ; A = (bit 0 of L) * 128
        ld (DIVQ+1),a
        ld a,l
        ld (DIVQ+2),a
        ld a,h
        ld (DIVQ+3),a                   ; DIVQ = |Z| * 32768
        ld de,(V_COSLAT)
        call DIV32_16                   ; DIVQ = |Z| * 32768 / cos(lat); C is kept
        ld hl,(DIVQ)
        bit 7,h
        jr nz,.none                     ; ratio of 32768 or more: never crosses the horizon
        bit 0,c
        jr z,.cpos
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                          ; HL = signed ratio
.cpos:  call ASIN16                     ; HL = arcsin, signed angle16
        ex de,hl
        ld hl,16384
        or a
        sbc hl,de                       ; HL = rising azimuth = 16384 - arcsin
        ld (RS_RISE),hl
        ex de,hl
        ld hl,0
        or a
        sbc hl,de                       ; HL = setting azimuth = -rise
        ld (RS_SET),hl
        ld hl,0
        ld (RS_FLAG),hl
        ld hl,(RS_RISE)
        xor a
        ret
.none:  ld a,2                          ; Z positive: circumpolar
        bit 0,c
        jr z,.fl
        ld a,1                          ; Z negative: never rises
.fl:    ld hl,0
        ld (RS_RISE),hl
        ld (RS_SET),hl
        ld l,a
        ld (RS_FLAG),hl                 ; H = 0, so the word is the flag
        ld hl,0
        ret

; ---------------------------------------------------------------- a site that can change
; The site is held in variables V_LAT, V_LON, V_SINLAT, V_COSLAT, V_HAOFF (kept together, in this order).
; INIT_SITE loads the Star Carr constants from constants.inc (so every earlier test stays exact). SET_SITE changes the site.
; SINALT, STAR_SIDEREAL, STAR_ALTAZ_U, STAR_ALTAZ_C, RISE_SET_AZ and HOUR_ANGLE read the variables.
INIT_SITE:
        ld hl,SITE_LAT16
        ld (V_LAT),hl
        ld hl,SITE_LON16
        ld (V_LON),hl
        ld hl,SITE_SINLAT_Q15
        ld (V_SINLAT),hl
        ld hl,SITE_COSLAT_Q15
        ld (V_COSLAT),hl
        ld hl,HA_OFF&$FFFF
        ld (V_HAOFF),hl
        ld hl,HA_OFF>>16
        ld (V_HAOFF+2),hl
        ret

; SET_SITE: In HL = latitude (signed angle16, +-16384 = +-90 deg, north positive), DE = longitude (angle16, east positive).
; Sets V_LAT, V_LON, V_SINLAT = SIN16(lat), V_COSLAT = COS16(lat) and
; V_HAOFF = (DAY_OFFSET + 1440 * signed longitude) mod (1440 * 65536): the hour-angle offset in minutes, Q16.
; 4 minutes per degree east, exact. Star Carr through this routine gives sin 26578, cos 19160 (the constants hold 26582,
; 19161: table interpolation) and V_HAOFF 32 less than HA_OFF; the hour angle at T0 is the same. Clobbers AF, BC, DE, HL, IX, DIVQ.
SET_SITE:
        ld (V_LAT),hl
        ld (V_LON),de
        call SIN16
        ld (V_SINLAT),hl
        ld hl,(V_LAT)
        call COS16
        ld (V_COSLAT),hl
        ld hl,(V_LON)
        ld c,0                          ; C = 1 if the longitude is negative (west)
        bit 7,h
        jr z,.pos
        ld c,1
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl                          ; HL = |longitude| (read as unsigned)
.pos:   push bc
        ld c,180
        call MULK_DIVQ                  ; DIVQ = |lon| * 180
        ld b,3
.sh:    ld hl,DIVQ                      ; times 8 = 1440 in all
        sla (hl)
        inc hl
        rl (hl)
        inc hl
        rl (hl)
        inc hl
        rl (hl)
        djnz .sh
        pop bc
        bit 0,c
        jr z,.add
        ld hl,DIVQ                      ; negative: DIVQ := 0 - DIVQ
        xor a
        sub (hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
.add:   ld hl,(DIVQ)
        ld de,DAY_OFFSET_MIN_FRAC16
        add hl,de
        ld (DIVQ),hl
        ld hl,(DIVQ+2)
        ld de,DAY_OFFSET_MIN_INT
        adc hl,de
        bit 7,h
        jr z,.st
        ld de,1440                      ; negative: add one day (1440 * 65536) so the offset stays positive
        add hl,de
.st:    ld (V_HAOFF+2),hl
        ld hl,(DIVQ)
        ld (V_HAOFF),hl
        ret

; ---------------------------------------------------------------- Moon distance and apparent size (Set B)
; MOON_DIST_P: In HL = anomalistic phase16 (0 = perigee). One-term model r/a = 1 - e cos(M), e = MOON_E_Q16 / 65536.
; Out: HL = r/a in Q15 (31,0xx to 34,5xx), also MD_R15; MD_RAT = Moon / Sun apparent diameter, Q14 (16384 = equal; Set B fixes the
; Sun at 1/110 rad and the Moon at 1/110 rad at mean distance, so this is a/r); MD_ER = Moon distance in Earth radii, Q8.8
; (60 Earth radii at the mean, MOON_RMEAN_Q8). Clobbers AF, BC, DE, HL, IX, DIVQ.
MOON_DIST_P:
        call COS16
        ex de,hl                        ; DE = cos M (signed Q15)
        ld hl,MOON_E_Q16/2              ; e in Q15
        call MULQ15                     ; HL = e cos M (signed Q15, floor)
        ex de,hl
        ld hl,32768
        or a
        sbc hl,de                       ; HL = 1 - e cos M (Q15)
        ld (MD_R15),hl
        ld c,MOON_RMEAN_Q8>>8           ; mean distance in whole Earth radii (60)
        call MULK_DIVQ                  ; DIVQ = 60 * r15 (24 bits)
        ld a,(DIVQ)
        rlca                            ; carry = bit 7 of the low byte
        ld hl,(DIVQ+1)                  ; (60 * r15) >> 8
        adc hl,hl                       ; (60 * r15) >> 7 = Earth radii in Q8.8
        ld (MD_ER),hl
        ld hl,(MD_R15)
        srl h
        rr l                            ; r/a in Q14
        ex de,hl                        ; DE = divisor, below 32768
        ld hl,0
        ld (DIVQ),hl
        ld hl,$1000
        ld (DIVQ+2),hl                  ; DIVQ = 2^28
        call DIV32_16                   ; DIVQ = 2^28 / r14 = a/r in Q14
        ld hl,(DIVQ)
        ld (MD_RAT),hl
        ld hl,(MD_R15)
        ret

; MOON_DIST: as MOON_DIST_P, with the anomalistic phase taken from T_STATE.
MOON_DIST:
        ld a,CLK_ANOMALISTIC
        call MULFRAC
        call PHASE16
        jp MOON_DIST_P

; MUL16U: In BC, DE (unsigned). Out DE:HL = BC * DE (DE = high word). Clobbers AF.
MUL16U:
        ld hl,0
        ld a,16
.l:     add hl,hl
        rl e
        rl d
        jr nc,.n
        add hl,bc
        jr nc,.n
        inc de
.n:     dec a
        jr nz,.l
        ret

; ISQRT32: In SQ_N (32 bits, at most 803,734,272). Out HL = floor(sqrt(N)) (Newton from above, three start values).
ISQRT32:
        ld hl,(SQ_N+2)
        ld a,h
        or a
        jr nz,.big
        ld a,l
        or a
        jr nz,.mid
        ld hl,(SQ_N)
        ld a,h
        or l
        ret z                           ; N = 0, HL = 0
        ld hl,256
        jr .st
.mid:   ld hl,4096
        jr .st
.big:   ld hl,32767
.st:    ld (SQ_X),hl
.it:    ld hl,(SQ_N)
        ld (DIVQ),hl
        ld hl,(SQ_N+2)
        ld (DIVQ+2),hl
        ld de,(SQ_X)
        call DIV32_16                   ; DIVQ = N / x
        ld hl,(DIVQ)
        ld de,(SQ_X)
        add hl,de
        srl h
        rr l                            ; (x + N / x) / 2
        push hl
        or a
        sbc hl,de
        pop hl
        jr nc,.done                     ; no longer smaller: x is the root
        ld (SQ_X),hl
        jr .it
.done:  ld hl,(SQ_X)
        ret

; TP_SQ_ADD: In HL = signed component. Adds its square to TP_SS. A = 1 if the magnitude is 1024 or more (far), else 0.
TP_SQ_ADD:
        bit 7,h
        jr z,.p
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
.p:     ld a,h
        cp 4
        jr c,.ok
        ld a,1
        ret
.ok:    ld b,h
        ld c,l
        ld d,h
        ld e,l
        call MUL16U
        ld bc,(TP_SS)
        add hl,bc
        ld (TP_SS),hl
        ld hl,(TP_SS+2)
        adc hl,de
        ld (TP_SS+2),hl
        xor a
        ret

; TP_VEC: In HL = ecliptic longitude, DE = latitude (STAR_SIDEREAL already called). Out SG_E, SG_N, SG_UP.
TP_VEC:
        call STAR_XYZ
        call STAR_ALTAZ_U
        jp STAR_ALTAZ_EN

TOPO_SEP:
        call STAR_SIDEREAL
        ld a,CLK_SOLAR_YEAR
        call MULFRAC
        call PHASE16
        ld de,0
        call TP_VEC                     ; the Sun: longitude = solar-year phase, latitude 0
        ld hl,(SG_E)
        ld (TP_ES),hl
        ld hl,(SG_N)
        ld (TP_NS),hl
        ld hl,(SG_UP)
        ld (TP_US),hl
        call MOON_LON
        push hl
        call MOON_LAT
        ex de,hl
        pop hl
        call TP_VEC                     ; the Moon
        ld hl,(SG_E)
        ld (TP_EM),hl
        ld hl,(SG_N)
        ld (TP_NM),hl
        ld hl,(SG_UP)
        ld (TP_UM),hl
        call MOON_DIST                  ; MD_RAT, MD_ER
        ld hl,0
        ld (DIVQ),hl
        ld hl,$0080
        ld (DIVQ+2),hl                  ; DIVQ = 2^23
        ld de,(MD_ER)
        call DIV32_16                   ; k = 2^23 / MD_ER = 1 / distance in Earth radii, Q15
        ld hl,(DIVQ)
        ld (TP_K),hl
        ld de,(TP_UM)
        call MULQ15
        ld (TP_KU),hl                   ; ku = k * u(Moon)
        ld bc,TP_RSQ4
        ld de,(MD_RAT)
        call MUL16U                     ; DE:HL = 2383 * ratio
        ld a,h
        rlca
        rlca
        and 3
        ld c,a
        ld b,0
        ex de,hl
        add hl,hl
        add hl,hl
        add hl,bc                       ; r1 = (2383 * ratio) >> 14
        push hl
        ld de,(TP_KU)
        call MULQ15
        pop de
        add hl,de                       ; Moon radius = r1 + r1 * ku
        ld (TP_RM),hl
        ld hl,TP_RSQ4
        ld (TP_RS),hl
        ld hl,(TP_EM)
        ld de,(TP_ES)
        or a
        sbc hl,de
        jp pe,.far
        push hl
        ld hl,(TP_KU)
        ld de,(TP_EM)
        call MULQ15
        pop de
        add hl,de
        ld (TP_DX),hl
        ld hl,(TP_NM)
        ld de,(TP_NS)
        or a
        sbc hl,de
        jp pe,.far
        push hl
        ld hl,(TP_KU)
        ld de,(TP_NM)
        call MULQ15
        pop de
        add hl,de
        ld (TP_DY),hl
        ld hl,(TP_UM)
        ld de,(TP_US)
        or a
        sbc hl,de
        jp pe,.far
        ld de,(TP_K)
        or a
        sbc hl,de
        push hl
        ld hl,(TP_UM)
        ld d,h
        ld e,l
        call MULQ15                     ; u(Moon) squared
        ex de,hl
        ld hl,(TP_K)
        call MULQ15                     ; k * u squared
        pop de
        add hl,de
        ld (TP_DZ),hl
        ld hl,0
        ld (TP_SS),hl
        ld (TP_SS+2),hl
        ld hl,(TP_DX)
        call TP_SQ_ADD
        or a
        jr nz,.far
        ld hl,(TP_DY)
        call TP_SQ_ADD
        or a
        jr nz,.far
        ld hl,(TP_DZ)
        call TP_SQ_ADD
        or a
        jr nz,.far
        ld a,(TP_SS)
        ld h,a
        ld l,0
        ld (SQ_N),hl
        ld hl,(TP_SS+1)
        ld (SQ_N+2),hl                  ; N = sum of squares * 256 (the separation comes out in Q4)
        call ISQRT32
        ld (TP_SEP),hl
        xor a
        ret
.far:   ld hl,65535
        ld (TP_SEP),hl
        ld a,1
        ret

; ECL_MAG: In TP_SEP, TP_RS, TP_RM (after TOPO_SEP). Out EM_CLASS (word; 0 none, 1 partial, 2 annular, 3 total, the SOLAR_CLASS codes),
; EM_MAG (word, Q14: 16384 = the Sun's whole diameter covered; above that for a total eclipse), A = class.
; magnitude = (RS + RM - SEP) / (2 RS) = ((RS + RM - SEP) * 8192) / RS. Total if RM >= RS and SEP <= RM - RS; annular if RM < RS and
; SEP <= RS - RM; partial otherwise while SEP < RS + RM. Clobbers AF, BC, DE, HL, IX, DIVQ.
ECL_MAG:
        ld hl,0
        ld (EM_MAG),hl
        ld de,(TP_SEP)
        ld hl,(TP_RS)
        ld bc,(TP_RM)
        add hl,bc                       ; RS + RM
        or a
        sbc hl,de                       ; RS + RM - SEP
        jr c,.none                      ; the discs do not touch (or far)
        ld a,h
        or l
        jr z,.none                      ; just touching
        ld b,h
        ld c,l
        ld de,8192
        call MUL16U                     ; DE:HL = n * 8192
        ld (DIVQ),hl
        ld (DIVQ+2),de
        ld de,(TP_RS)
        call DIV32_16
        ld hl,(DIVQ)
        ld (EM_MAG),hl
        ld hl,(TP_RM)
        ld de,(TP_RS)
        or a
        sbc hl,de                       ; RM - RS
        jr c,.ann
        ld de,(TP_SEP)
        or a
        sbc hl,de
        jr c,.part                      ; RM - RS < SEP
        ld a,3
        jr .set
.ann:   ld hl,(TP_RS)
        ld de,(TP_RM)
        or a
        sbc hl,de                       ; RS - RM
        ld de,(TP_SEP)
        or a
        sbc hl,de
        jr c,.part                      ; RS - RM < SEP
        ld a,2
        jr .set
.part:  ld a,1
        jr .set
.none:  xor a
.set:   ld l,a
        ld h,0
        ld (EM_CLASS),hl
        ret

; ---------------------------------------------------------------- eclipse at a site: contact times
; ECL_SITE: In EC_TB (4 bytes: the geocentric true-conjunction minute, from TRUE_CONJ) and the site (V_ variables). It changes T_STATE
; (every probe is one TOPO_SEP call at EC_TB + an offset), so the caller saves and restores T_STATE. About 70 probes.
; Out (14 bytes, in this order): EC_CLASS (0 none, 1 partial, 2 annular, 3 total, at the greatest eclipse), EC_MAG (Q14, as ECL_MAG),
; EC_T1 first contact, EC_T2 second contact (start of totality or annularity), EC_T3 third contact, EC_T4 last contact, EC_GMAX the
; greatest eclipse; times are signed minute offsets from EC_TB. EC_T2 and EC_T3 mean something only when EC_CLASS is 2 or 3.
; Search: the separation curve is a V, but rounding adds about +-2 units of jitter per minute, as large as its slope near the bottom,
; so the minimum comes from the smallest value over short scans (25 probes 20 minutes apart, then 11 probes 4 apart, then 7 probes 1
; apart); each contact is found by bisection (first or last minute that the discs overlap, sep < RS + RM, or are central,
; sep <= |RM - RS|). A = class on return.
EC_PROBE:                               ; In HL = offset (signed minutes). T_STATE = EC_TB + offset, then TOPO_SEP (HL = sep, TP_ values set)
        push hl
        ld hl,(EC_TB)
        ld (T_STATE),hl
        ld hl,(EC_TB+2)
        ld (T_STATE+2),hl
        pop hl
        ld de,0
        bit 7,h
        jr z,.p
        dec de
.p:     call ADDT
        jp TOPO_SEP

EC_OVL:                                 ; A = 1 if the discs overlap at the last probe (sep < RS + RM), else 0
        ld hl,(TP_RS)
        ld de,(TP_RM)
        add hl,de
        ld de,(TP_SEP)
        or a
        sbc hl,de
        jr c,.f
        ld a,h
        or l
        jr z,.f
        ld a,1
        ret
.f:     xor a
        ret

EC_CEN:                                 ; A = 1 if the Moon covers (or sits inside) the Sun's disc at the last probe (sep <= |RM - RS|)
        ld hl,(TP_RM)
        ld de,(TP_RS)
        or a
        sbc hl,de
        jr nc,.p
        ld a,l
        cpl
        ld l,a
        ld a,h
        cpl
        ld h,a
        inc hl
.p:     ld de,(TP_SEP)
        or a
        sbc hl,de
        jr c,.f
        ld a,1
        ret
.f:     xor a
        ret

EC_SCAN:                                ; In HL = first offset, B = number of probes, C = step. Out HL = the offset with the smallest sep (the first one)
        ld (EC_D),hl
        ld (EC_BD),hl
        ld hl,65535
        ld (EC_BEST),hl
        ld a,b
        ld (EC_N),a
        ld a,c
        ld (EC_STEP),a
.l:     ld hl,(EC_D)
        call EC_PROBE
        ld de,(EC_BEST)
        or a
        sbc hl,de
        jr nc,.n                        ; not smaller than the best so far
        ld hl,(TP_SEP)
        ld (EC_BEST),hl
        ld hl,(EC_D)
        ld (EC_BD),hl
.n:     ld hl,(EC_D)
        ld a,(EC_STEP)
        ld e,a
        ld d,0
        add hl,de
        ld (EC_D),hl
        ld hl,EC_N
        dec (hl)
        jr nz,.l
        ld hl,(EC_BD)
        ret

; EC_BIS: bisection between EC_LO and EC_HI (signed offsets, more than 1 apart). EC_PS = 0 overlap, 1 central. EC_MODE = 0: EC_LO is
; false and EC_HI true, returns the first true minute (HL = EC_HI); EC_MODE = 1: EC_LO true and EC_HI false, returns the last true minute (HL = EC_LO).
EC_BIS:
.l:     ld hl,(EC_HI)
        ld de,(EC_LO)
        or a
        sbc hl,de
        ld a,h
        or a
        jr nz,.go
        ld a,l
        cp 2
        jr c,.done
.go:    ld hl,(EC_LO)
        ld de,(EC_HI)
        add hl,de
        sra h
        rr l                            ; mid = (lo + hi) >> 1 (floor)
        ld (EC_MID),hl
        call EC_PROBE
        ld a,(EC_PS)
        or a
        jr nz,.cen
        call EC_OVL
        jr .got
.cen:   call EC_CEN
.got:   ld c,a
        ld a,(EC_MODE)
        xor c                           ; 1: the new mid replaces EC_HI, 0: it replaces EC_LO
        ld hl,(EC_MID)
        jr z,.setlo
        ld (EC_HI),hl
        jr .l
.setlo: ld (EC_LO),hl
        jr .l
.done:  ld a,(EC_MODE)
        or a
        ld hl,(EC_HI)
        ret z
        ld hl,(EC_LO)
        ret

ECL_SITE:
        ld hl,EC_CLASS
        ld de,EC_CLASS+1
        ld bc,13
        ld (hl),0
        ldir                            ; the 14 output bytes = 0
        ld hl,-240
        ld b,25
        ld c,20
        call EC_SCAN
        ld de,-20
        add hl,de
        ld b,11
        ld c,4
        call EC_SCAN
        ld de,-3
        add hl,de
        ld b,7
        ld c,1
        call EC_SCAN
        ld (EC_G),hl                    ; greatest eclipse
        call EC_PROBE
        ld hl,(TP_US)
        ld (EC_UP),hl                   ; the Sun's up component at the greatest eclipse
        call EC_OVL
        or a
        ret z                           ; no eclipse at this site
        call ECL_MAG
        ld hl,(EM_CLASS)
        ld (EC_CLASS),hl
        ld hl,(EM_MAG)
        ld (EC_MAG),hl
        call EC_CEN
        ld (EC_CF),a                    ; central at the greatest eclipse?
        xor a
        ld (EC_PS),a
        ld (EC_MODE),a
        ld hl,(EC_G)
        ld (EC_HI),hl
        ld de,-240
        add hl,de
        ld (EC_LO),hl
        call EC_BIS
        ld (EC_T1),hl                   ; first contact
        ld a,1
        ld (EC_MODE),a
        ld hl,(EC_G)
        ld (EC_LO),hl
        ld de,240
        add hl,de
        ld (EC_HI),hl
        call EC_BIS
        ld (EC_T4),hl                   ; last contact
        ld a,(EC_CF)
        or a
        jr z,.fin
        ld a,1
        ld (EC_PS),a
        xor a
        ld (EC_MODE),a
        ld hl,(EC_G)
        ld (EC_HI),hl
        ld de,-60
        add hl,de
        ld (EC_LO),hl
        call EC_BIS
        ld (EC_T2),hl                   ; second contact
        ld a,1
        ld (EC_MODE),a
        ld hl,(EC_G)
        ld (EC_LO),hl
        ld de,60
        add hl,de
        ld (EC_HI),hl
        call EC_BIS
        ld (EC_T3),hl                   ; third contact
.fin:   ld hl,(EC_G)
        ld (EC_GMAX),hl
        ld a,(EC_CLASS)
        ret

; ---------------------------------------------------------------- the next eclipse visible at the site
; SITE_ECL: In T_STATE = the time to search from, and the site (V_ variables). Out A = 1 if an eclipse visible at the site was found among the
; next 10 eclipses, else 0. Visible = some of the Sun's disc is covered at the site's greatest eclipse and the Sun is above the horizon
; then (EC_UP above 0). On success EC_TB (the geocentric true conjunction) and the 14 bytes from EC_CLASS describe it, and EC_UP is the Sun's
; up component at the greatest eclipse (signed Q15). T_STATE is restored. NEXT_ECLIPSE and TRUE_CONJ supply each candidate; one whose
; conjunction is more than 240 minutes before the start is skipped, and after each miss the search resumes 800 minutes after that conjunction
; (past the next mean new moon). Slow: every candidate costs up to about 70 probes, a miss about 43.
SITE_ECL:
        ld hl,T_STATE
        ld de,SE_T0
        ld bc,4
        ldir                            ; save the start time
        ld a,10
        ld (SE_N),a
.lp:    call NEXT_ECLIPSE               ; B, HL = k, A = geocentric class
        or a
        jr z,.fail
        call TRUE_CONJ                  ; DE:HL = true conjunction minute
        ld (EC_TB),hl
        ld (EC_TB+2),de
        ld hl,(SE_T0)
        ld de,(EC_TB)
        or a
        sbc hl,de
        push hl                         ; low word of (start - conjunction)
        ld hl,(SE_T0+2)
        ld de,(EC_TB+2)
        sbc hl,de
        bit 7,h
        jr nz,.late                     ; negative: the conjunction is after the start
        ld a,h
        or l
        jr nz,.old                      ; 65536 or more minutes after the conjunction
        pop hl
        ld de,241
        or a
        sbc hl,de
        jr nc,.skip                     ; 241 or more minutes after: it is over
        jr .ok
.late:  pop hl
        jr .ok
.old:   pop hl
        jr .skip
.ok:    call ECL_SITE
        or a
        jr z,.skip
        ld hl,(EC_UP)
        bit 7,h
        jr nz,.skip                     ; the Sun is below the horizon
        ld a,h
        or l
        jr z,.skip
        ld hl,SE_T0
        ld de,T_STATE
        ld bc,4
        ldir
        ld a,1
        ret
.skip:  ld hl,(EC_TB)
        ld (T_STATE),hl
        ld hl,(EC_TB+2)
        ld (T_STATE+2),hl
        ld hl,800
        ld de,0
        call ADDT
        ld hl,SE_N
        dec (hl)
        jp nz,.lp
.fail:  ld hl,SE_T0
        ld de,T_STATE
        ld bc,4
        ldir
        xor a
        ret

; ---------------------------------------------------------------- sky step 5a: star cache
; The catalogue (STAR_TABLE, 4 bytes per star, longitude at the anchor) is turned into X, Y, Z (signed Q15, 6 bytes
; per star) in STAR_CACHE. The shift PREC_SHIFT is added to each longitude, then STAR_XYZ runs. Latitude is 10 bits:
; byte 2 plus bits 1-0 of byte 3, angle16 = value * 32.
; STAR_CACHE_CHECK: call before drawing. Rebuilds if the cache has never been built, or if the precession shift has
; moved 18 units (0.1 deg, about 7 years) or more since the last build; a jump is covered because the shift itself
; is compared. Clobbers everything. STAR_CACHE_BUILD: always rebuilds (about half a second at 3.5 MHz).
STAR_CACHE_CHECK:
        call PREC_SHIFT                 ; HL = shift now
        ld a,(CACHE_OK)
        or a
        jp z,STAR_CACHE_BUILD
        ld de,(CACHE_PS)
        or a
        sbc hl,de                       ; HL = change since the last build (signed)
        bit 7,h
        jr z,.pos
        ld a,h
        cpl
        ld h,a
        ld a,l
        cpl
        ld l,a
        inc hl                          ; absolute value
.pos:   ld de,CACHE_STEP
        or a
        sbc hl,de
        ret c                           ; change below 18 units: cache still good
STAR_CACHE_BUILD:
        call PREC_SHIFT
        ld (CACHE_PS),hl
        ld hl,STAR_TABLE
        ld (CB_SRC),hl
        ld hl,STAR_CACHE
        ld (CB_DST),hl
        ld hl,STAR_COUNT
        ld (CB_N),hl
.l:     ld hl,(CB_SRC)
        ld e,(hl)
        inc hl
        ld d,(hl)                       ; DE = longitude at the anchor
        inc hl
        ld c,(hl)                       ; latitude, low 8 bits
        inc hl
        ld a,(hl)
        inc hl
        ld (CB_SRC),hl
        and 3
        ld b,a                          ; BC = 10-bit latitude field
        bit 1,b
        jr z,.p
        ld a,b
        or $FC                          ; sign-extend
        ld b,a
.p:     ld h,b
        ld l,c
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl
        add hl,hl                       ; latitude as angle16 (value * 32)
        push hl
        ld hl,(CACHE_PS)
        add hl,de                       ; longitude now
        pop de                          ; DE = latitude
        call STAR_XYZ
        ld hl,SK_X
        ld de,(CB_DST)
        ld bc,6
        ldir
        ld (CB_DST),de
        ld hl,(CB_N)
        dec hl
        ld (CB_N),hl
        ld a,h
        or l
        jr nz,.l
        ld a,1
        ld (CACHE_OK),a
        ret
; rebuild rule: +1 day shift 0 (rebuild False); +10 years shift 26 (rebuild True)
; 5259491 = 80 * 65536 + 16611; T end 4256540579 (limit 4294967295)

ENGINE_SKY EQU 0                       ; 1 = include the engine's own Layer 2 sky screen (SKY_INIT, SKY_SHOW, SKY_PAINT)
        IF ENGINE_SKY
; ---------------------------------------------------------------- sky step 3: layer 2 (320 x 256, 8 bits per pixel)
; Hardware facts below are from memory of the Next documentation (not checked here): NextReg $70 bits 5-4 = 01 selects
; 320x256; $12 = first 16K bank of layer 2 (9, so 8K pages 18 to 27); $18 is the layer 2 clip window (four writes,
; $1C bit 0 resets the write order; in 320 mode x is in units of 2 pixels); port $123B bit 1 shows layer 2; $50 maps an 8K
; page into $0000-$1FFF (slot 0). Layer 2 memory is column by column: byte address = x * 256 + y.
; Palette index = RRRGGGBB (0 = black, $FF = white). Index $E3 is the transparent colour.

; SKY_INIT: set layer 2 up in 320x256 mode, clear it to black and leave it hidden. Clobbers AF, BC, DE, HL.
SKY_INIT:
        ld a,0                          ; slot 0 is borrowed for Layer 2 pixels: save the caller's mapping
        ld b,18
        call MMU_MapPage
        call SKY_INIT_BODY
        jp MMU_RestorePage              ; and give slot 0 back
SKY_INIT_BODY:
        nextreg $70,$10
        nextreg $12,9
        nextreg $1C,1
        nextreg $18,0
        nextreg $18,159
        nextreg $18,0
        nextreg $18,255
        ld a,18
        ld (SKY_PG),a
.pg:    ld a,(SKY_PG)
        nextreg $50,a
        ld hl,0
        ld (hl),0
        ld de,1
        ld bc,$1FFF
        ldir
        ld hl,SKY_PG
        inc (hl)
        ld a,(hl)
        cp 28
        jr nz,.pg
        ld bc,$123B
        xor a
        out (c),a                       ; layer 2 hidden until S is pressed
        ret

; PLOT_L2: HL = x (0 to 319), E = y (0 to 255), A = colour. Clobbers AF, BC, DE, HL.
PLOT_L2:
        ld d,a                          ; colour
        ld a,l
        and %11100000
        rlca
        rlca
        rlca                            ; x / 32 low part
        ld c,a
        ld a,h
        add a,a
        add a,a
        add a,a
        or c
        add a,18                        ; page = 18 + x / 32
        nextreg $50,a
        ld a,l
        and 31
        ld h,a                          ; address high byte = x mod 32
        ld l,e                          ; address low byte = y
        ld (hl),d
        ret

; ---------------------------------------------------------------- sky step 3b: the sky view
; Keys: S shows or hides the sky, Z and X turn the view 20 degrees left and right. The view is 320 pixels = 106.7 degrees
; (3 pixels per degree), centred on SKY_CEN (angle16 azimuth, 32768 = south), horizon on the bottom row.
; SKY_PROJ is the projection and can be swapped for another: In HL = azimuth, DE = altitude (signed angle16).
; Out carry set = not visible; else HL = x (0 to 319), E = y (0 to 255).
SKY_PROJ:
        ld (SJ_ALT),de
        ld de,(SKY_CEN)
        or a
        sbc hl,de                       ; azimuth - centre, signed
        ld de,540                       ; 540 / 32768 of an angle16 unit = 3 pixels per degree
        call MULQ15
        ld de,160
        add hl,de
        bit 7,h
        jr nz,.no
        ld a,h
        or a
        jr z,.xok
        cp 1
        jr nz,.no
        ld a,l
        cp 64
        jr nc,.no
.xok:   push hl
        ld hl,(SJ_ALT)
        bit 7,h
        jr nz,.no2                      ; below the horizon
        ld de,540
        call MULQ15
        ld a,h
        or a
        jr nz,.no2
        ld a,255
        sub l
        ld e,a
        pop hl
        or a
        ret
.no2:   pop hl
.no:    scf
        ret

; DOT_L2: HL = x, E = y (centre), A = colour, B = half size (0 = 1 pixel, 1 = 3x3, 2 = 5x5). A dot that would touch
; the edge of the screen is not drawn. Clobbers all.
DOT_L2:
        bit 7,b
        jp nz,GLYPH_L2                  ; half size with bit 7 set = a planet glyph
        ld (SD_X),hl
        ld (SD_C),a
        ld a,e
        ld (SD_Y),a
        ld c,b                          ; C = half size
        ld a,(SD_Y)
        cp c
        ret c
        ld b,a
        ld a,255
        sub c
        cp b
        ret c
        ld hl,(SD_X)
        ld e,c
        ld d,0
        or a
        sbc hl,de
        ret c
        ld (SD_X0),hl                   ; left edge
        ld hl,319
        or a
        sbc hl,de
        ld de,(SD_X)
        or a
        sbc hl,de
        ret c
        ld a,(SD_Y)
        sub c
        ld (SD_Y0),a                    ; top edge
        ld a,c
        add a,a
        inc a
        ld (SD_N),a
        xor a
        ld (SD_J),a
.j:     xor a
        ld (SD_I),a
.i:     ld hl,(SD_X0)
        ld a,(SD_I)
        ld e,a
        ld d,0
        add hl,de
        ld a,(SD_Y0)
        ld e,a
        ld a,(SD_J)
        add a,e
        ld e,a
        ld a,(SD_C)
        call PLOT_L2
        ld hl,SD_I
        inc (hl)
        ld a,(hl)
        ld hl,SD_N
        cp (hl)
        jr nz,.i
        ld hl,SD_J
        inc (hl)
        ld a,(hl)
        ld hl,SD_N
        cp (hl)
        jr nz,.j
        ret

; SKY_OBJ: work out one object's place on screen and add it to the new list (nothing is drawn yet).
; In HL = ecliptic longitude, DE = ecliptic latitude (signed angle16), A = colour, B = half size.
; List entries are 5 bytes: x (2), y, half size, colour.
SKY_OBJ:
        ld (SO_C),a
        ld a,b
        ld (SO_H),a
        call STAR_XYZ
        call STAR_ALTAZ
SKY_OBJ_ADD:                            ; HL = altitude, SG_AZ, SO_C and SO_H set: project and add to the list
        ex de,hl                        ; DE = altitude
        ld hl,(SG_AZ)
        call SKY_PROJ
        ret c
        ld a,(SKY_NN)
        cp SKY_MAX
        ret nc
        push hl                         ; x
        push de                         ; E = y
        ld l,a
        ld h,0
        ld e,a
        ld d,0
        add hl,hl
        add hl,hl
        add hl,de                       ; index * 5
        ld de,SKY_NEW
        add hl,de
        pop de
        pop bc                          ; BC = x
        ld (hl),c
        inc hl
        ld (hl),b
        inc hl
        ld (hl),e
        inc hl
        ld a,(SO_H)
        ld (hl),a
        inc hl
        ld a,(SO_C)
        ld (hl),a
        ld hl,SKY_NN
        inc (hl)
        ret

; GLYPH_L2: draw (or, with colour 0, erase) a planet glyph. HL = x and E = y of the planet dot's centre, A = colour,
; B = $80 + planet number (0 Mercury to 4 Saturn). The glyph is 7 wide x 8 high with its top-left corner 3 pixels right
; and 9 pixels above the dot centre. Not drawn if that would pass the top or right edge. Clobbers all.
GLYPH_L2:
        ld (GY_C),a
        ld a,b
        and 7
        add a,a
        add a,a
        add a,a
        ld (GY_O),a                     ; glyph number * 8
        ld a,e
        cp 9
        ret c                           ; too near the top
        sub 9
        ld (GY_Y),a
        ld de,3
        add hl,de
        ld (GY_X),hl                    ; left edge
        ld de,314
        or a
        sbc hl,de
        ret nc                          ; would pass the right edge
        xor a
        ld (GY_J),a
.r:     ld a,(GY_O)
        ld e,a
        ld a,(GY_J)
        add a,e
        ld e,a
        ld d,0
        ld hl,GLYPH_TAB
        add hl,de
        ld a,(hl)
        ld (GY_B),a                     ; this row, leftmost column in bit 7
        xor a
        ld (GY_I),a
.c:     ld a,(GY_B)
        add a,a
        ld (GY_B),a
        jr nc,.n
        ld hl,(GY_X)
        ld a,(GY_I)
        ld e,a
        ld d,0
        add hl,de
        ld a,(GY_Y)
        ld e,a
        ld a,(GY_J)
        add a,e
        ld e,a
        ld a,(GY_C)
        call PLOT_L2
.n:     ld hl,GY_I
        inc (hl)
        ld a,(hl)
        cp 7
        jr nz,.c
        ld hl,GY_J
        inc (hl)
        ld a,(hl)
        cp 8
        jp nz,.r
        ret

; SKY_GLYPH: call straight after SKY_OBJ for planet SKY_K, with SO_N0 = SKY_NN from before. If the planet dot was added,
; add a second list entry at the same place with half size $80 + planet number, which SKY_PAINT draws as the glyph.
SKY_GLYPH:
        ld a,(SKY_NN)
        ld hl,SO_N0
        cp (hl)
        ret z                           ; the planet was not added
        cp SKY_MAX
        ret nc                          ; no room for the glyph
        dec a
        ld l,a
        ld h,0
        ld d,h
        ld e,l
        add hl,hl
        add hl,hl
        add hl,de                       ; * 5
        ld de,SKY_NEW
        add hl,de                       ; HL = the planet's entry
        push hl
        ld de,5
        add hl,de
        ex de,hl                        ; DE = the next entry
        pop hl
        ld bc,5
        ldir                            ; copy x, y, half size, colour
        dec de
        dec de                          ; DE = the new entry's half size byte
        ld a,(SKY_K)
        or $80
        ld (de),a
        ld hl,SKY_NN
        inc (hl)
        ret

GLYPH_TAB:                              ; Mercury, Venus, Mars, Jupiter, Saturn: 8 rows each, leftmost column in bit 7
        DB $44, $38, $44, $44, $38, $10, $38, $10     ; Mercury
        DB $38, $44, $44, $38, $10, $7C, $10, $10     ; Venus
        DB $1E, $0A, $12, $70, $88, $88, $88, $70     ; Mars
        DB $60, $90, $10, $10, $FE, $10, $10, $10     ; Jupiter
        DB $20, $70, $20, $38, $24, $24, $24, $26     ; Saturn

; SKY_PAINT: erase the objects on screen (the old list) and draw the new list, one quick pass, so the screen
; changes in a fraction of a frame. Then the new list becomes the old list.
SKY_PAINT:
        ld a,0                          ; slot 0 is borrowed for Layer 2 pixels: save the caller's mapping
        ld b,18
        call MMU_MapPage
        call SKY_PAINT_BODY
        jp MMU_RestorePage              ; and give slot 0 back
SKY_PAINT_BODY:
        ld a,(SKY_N)
        or a
        jr z,.draw
        ld (SE_K),a
        ld hl,SKY_LIST
.e:     ld c,(hl)
        inc hl
        ld b,(hl)
        inc hl
        ld e,(hl)
        inc hl
        ld a,(hl)
        inc hl
        inc hl                          ; skip the colour
        push hl
        ld h,b
        ld l,c
        ld b,a
        xor a
        call DOT_L2
        pop hl
        ld a,(SE_K)
        dec a
        ld (SE_K),a
        jr nz,.e
.draw:  ld a,(SKY_NN)
        ld (SKY_N),a
        or a
        ret z
        ld (SE_K),a
        ld hl,SKY_NEW
.d:     ld c,(hl)
        inc hl
        ld b,(hl)
        inc hl
        ld e,(hl)
        inc hl
        ld a,(hl)
        inc hl
        ld d,(hl)                       ; D = colour
        inc hl
        push hl
        ld h,b
        ld l,c
        ld b,a
        ld a,d
        call DOT_L2
        pop hl
        ld a,(SE_K)
        dec a
        ld (SE_K),a
        jr nz,.d
        ld a,(SKY_NN)
        ld l,a
        ld h,0
        ld c,a
        ld b,0
        add hl,hl
        add hl,hl
        add hl,bc                       ; bytes = count * 5
        ld b,h
        ld c,l
        ld hl,SKY_NEW
        ld de,SKY_LIST
        ldir
        ret

; SKY_DRAW: work out the catalogue stars (SKY_STARS), then the Sun, Moon and five planets, for the current T_STATE, then paint them.
SKY_DRAW:
        xor a
        ld (SKY_NN),a
        call SKY_STARS
        ld a,CLK_SOLAR_YEAR
        call MULFRAC
        ld hl,(PHASE48+4)               ; Sun longitude, latitude 0
        ld de,0
        ld a,$FC
        ld b,2
        call SKY_OBJ
        call MOON_LON
        ld (SO_L),hl
        call MOON_LAT
        ex de,hl
        ld hl,(SO_L)
        ld a,$DF
        ld b,2
        call SKY_OBJ
        xor a
        ld (SKY_K),a
.pl:    ld a,(SKY_NN)
        ld (SO_N0),a
        ld a,(SKY_K)
        call GEO_LAT
        ex de,hl
        ld hl,(PG_TH)
        ld a,(SKY_K)
        ld c,a
        ld b,0
        push hl
        ld hl,PL_COLOURS
        add hl,bc
        ld a,(hl)
        pop hl
        ld b,1
        call SKY_OBJ
        call SKY_GLYPH
        ld hl,SKY_K
        inc (hl)
        ld a,(hl)
        cp 5
        jr nz,.pl
        call SKY_PAINT
        ld hl,T_STATE                   ; remember what was drawn
        ld de,SKY_LT
        ld bc,4
        ldir
        ld hl,(SKY_CEN)
        ld (SKY_LC),hl
        ret
; SKY_STARS: add every cached star that is above the horizon and in view to the new list. Brightness picks the colour
; from STAR_PAL (level * 4 + colour class); levels 6 and 7 are drawn 3 x 3, the rest 1 pixel. Twelve list places are kept
; free for the Sun, Moon, planets and planet glyphs. Stars are brightest first, so a full list drops the faintest.
SKY_STARS:
        call STAR_CACHE_CHECK
        call STAR_SIDEREAL
        ld hl,STAR_CACHE
        ld (SS_PTR),hl
        ld hl,STAR_TABLE+3
        ld (SS_TAB),hl
        ld hl,STAR_COUNT
        ld (SS_N),hl
.l:     ld hl,(SS_PTR)
        ld de,SK_X
        ld bc,6
        ldir
        ld (SS_PTR),hl
        call STAR_ALTAZ_U
        bit 7,h
        jp nz,.n                        ; below the horizon
        ld a,(SKY_NN)
        cp SKY_MAX-12
        jp nc,.n                        ; list full
        call STAR_ALTAZ_C
        ld hl,(SS_TAB)
        ld a,(hl)
        ld c,a
        rlca
        rlca
        rlca
        and 7
        ld b,a                          ; B = brightness level
        ld a,c
        rrca
        rrca
        and 3
        ld e,a                          ; E = colour class
        ld a,b
        add a,a
        add a,a
        add a,e
        ld e,a
        ld d,0
        ld hl,STAR_PAL
        add hl,de
        ld a,(hl)
        ld (SO_C),a
        ld a,b
        cp 6
        ld a,0
        jr c,.s
        inc a
.s:     ld (SO_H),a
        ld hl,(SG_ALT)
        call SKY_OBJ_ADD
.n:     ld hl,(SS_TAB)
        ld de,4
        add hl,de
        ld (SS_TAB),hl
        ld hl,(SS_N)
        dec hl
        ld (SS_N),hl
        ld a,h
        or l
        jp nz,.l
        ret
STAR_PAL:                               ; RRRGGGBB by level (0 faint to 7 bright) x class (blue-white, white, orange, red)
        DB $29, $49, $44, $44, $49, $49, $48, $44
        DB $4D, $6D, $69, $64, $6E, $92, $8D, $89
        DB $72, $92, $8D, $89, $96, $B6, $B1, $AD
        DB $BB, $DB, $D5, $CD, $DB, $FF, $F5, $F1
PL_COLOURS: DB $92,$FF,$E0,$F0,$EC             ; Mercury grey, Venus white, Mars red, Jupiter orange, Saturn gold

; SKY_SHOW: apply SKY_ON. On: show layer 2, draw the horizon line, draw the sky. Off: hide layer 2.
SKY_SHOW:
        ld a,0                          ; slot 0 is borrowed for Layer 2 pixels: save the caller's mapping
        ld b,18
        call MMU_MapPage
        call SKY_SHOW_BODY
        jp MMU_RestorePage              ; and give slot 0 back
SKY_SHOW_BODY:
        ld a,(SKY_ON)
        or a
        jr z,.off
        ld bc,$123B
        ld a,2
        out (c),a
        ld hl,0
        ld (SKY_I),hl
.h:     ld hl,(SKY_I)
        ld e,255
        ld a,$1C
        call PLOT_L2
        ld hl,(SKY_I)
        inc hl
        ld (SKY_I),hl
        ld a,l
        xor $40
        ld b,a
        ld a,h
        xor 1
        or b
        jr nz,.h
        jp SKY_DRAW                     ; SKY_PAINT erases the objects left from last time
.off:   ld bc,$123B
        xor a
        out (c),a
        ret

; SKY_TICK: redraw if the sky is showing and T_STATE or the view has changed since the last draw (so a paused sky
; does not flicker). Called from the display chain every 8th frame and after a pan.
SKY_TICK:
        ld a,(SKY_ON)
        or a
        ret z
        ld hl,T_STATE
        ld de,SKY_LT
        ld b,4
.c:     ld a,(de)
        cp (hl)
        jr nz,.go
        inc hl
        inc de
        djnz .c
        ld hl,(SKY_CEN)
        ld de,(SKY_LC)
        or a
        sbc hl,de
        ret z
.go:    jp SKY_DRAW

; SOLAR_AT: In HL = signed minute offset from EC_TB. Out HL = local solar minute of day (0..1439), as SHOW_SUN computes it. T_STATE restored.
SOLAR_AT:
        push hl
        ld hl,T_STATE
        ld de,SM_SAVE
        ld bc,4
        ldir
        ld hl,(EC_TB)
        ld (T_STATE),hl
        ld hl,(EC_TB+2)
        ld (T_STATE+2),hl
        pop hl
        ld de,0
        bit 7,h
        jr z,.p
        dec de
.p:     call ADDT
        call HOUR_ANGLE
        ld c,45
        call MULK_DIVQ
        ld de,2048
        call DIV32_16
        ld hl,(DIVQ)
        ld de,720
        add hl,de
        ld de,1440
        or a
        sbc hl,de
        jr nc,.ok
        add hl,de
.ok:    push hl
        ld hl,SM_SAVE
        ld de,T_STATE
        ld bc,4
        ldir
        pop hl
        ret

        ENDIF

; ---------------------------------------------------------------- OBSCURE
; In TP_SEP (d), TP_RS (R), TP_RM (r). Out OB_F = fraction of the Sun's area covered (Q13, 8192 = all), OB_PCT = percent (rounded), A = percent.
; Lens area = r^2 a + R^2 b - d h; a, b = 16384 - ASIN16(x) with x1 = (d^2+r^2-R^2)/(2dr), x2 = (d^2+R^2-r^2)/(2dR);
; F = b/4 + (r/R)^2 a - (d/R) sin(b) / pi. Model: obsc_reference.py (worst error 0.0006 of the Sun's area).
OBSCURE:
        ld hl,(TP_SEP)
        ld (OB_D),hl
        ld hl,(TP_RS)
        ld (OB_R),hl
        ld hl,(TP_RM)
        ld (OB_M),hl
        ld de,(OB_D)
        ld hl,(OB_R)
        ld bc,(OB_M)
        add hl,bc
        or a
        sbc hl,de                       ; R + r - d
        jp c,.zero
        jp z,.zero
        ld hl,(OB_M)
        ld de,(OB_R)
        or a
        sbc hl,de                       ; r - R
        jr nc,.pos
        xor a
        ld (OB_BIG),a
        ex de,hl
        ld hl,0
        or a
        sbc hl,de                       ; HL = R - r
        jr .cmp
.pos:   ld a,1
        ld (OB_BIG),a
.cmp:   ld de,(OB_D)
        or a
        sbc hl,de                       ; |r - R| - d
        jr c,.lens
        ld a,(OB_BIG)                   ; central: total, or annular (r/R)^2
        or a
        jr z,.ann
        ld hl,8192
        jp .done
.ann:   call OB_RHO2
        jp .done
.lens:  ld bc,(OB_D)
        ld de,(OB_D)
        call MUL16U
        ld (OB_D2),hl
        ld (OB_D2+2),de
        ld bc,(OB_M)
        ld de,(OB_M)
        call MUL16U
        ld (OB_W),hl
        ld (OB_W+2),de
        ld bc,(OB_R)
        ld de,(OB_R)
        call MUL16U
        push hl
        ld hl,(OB_W)
        pop bc
        or a
        sbc hl,bc
        ld (OB_W),hl
        ld hl,(OB_W+2)
        sbc hl,de
        ld (OB_W+2),hl                  ; W = r^2 - R^2
        ld hl,(OB_D2)
        ld bc,(OB_W)
        add hl,bc
        ld (OB_N1),hl
        ld hl,(OB_D2+2)
        ld bc,(OB_W+2)
        adc hl,bc
        ld (OB_N1+2),hl                 ; N1 = d^2 + W
        ld hl,(OB_D2)
        ld bc,(OB_W)
        or a
        sbc hl,bc
        ld (OB_N2),hl
        ld hl,(OB_D2+2)
        ld bc,(OB_W+2)
        sbc hl,bc
        ld (OB_N2+2),hl                 ; N2 = d^2 - W
        ld hl,OB_N1
        ld de,(OB_M)
        call OB_X
        call ASIN16
        ex de,hl
        ld hl,16384
        or a
        sbc hl,de
        ld (OB_A),hl
        ld hl,OB_N2
        ld de,(OB_R)
        call OB_X
        call ASIN16
        ex de,hl
        ld hl,16384
        or a
        sbc hl,de
        ld (OB_B),hl
        call OB_RHO2                    ; HL = (r/R)^2, Q13
        ex de,hl
        ld hl,(OB_A)
        ld a,h
        cp $80
        jr c,.a1
        ld hl,32767
.a1:    call MULQ15                     ; HL = rho2 * a / 32768
        ld (OB_T2),hl
        ld hl,(OB_D)
        ld b,13
        call OB_DIVR                    ; HL = d / R, Q13
        push hl
        ld hl,(OB_B)
        call SIN16
        ex de,hl
        pop hl
        call MULQ15
        ld de,INV_PI
        call MULQ15                     ; HL = (d/R) sin(b) / pi
        ex de,hl
        ld hl,(OB_B)
        srl h
        rr l
        srl h
        rr l
        ld bc,(OB_T2)
        add hl,bc
        or a
        sbc hl,de
        bit 7,h
        jr z,.p1
        ld hl,0
        jr .done
.p1:    push hl
        ld de,8193
        or a
        sbc hl,de
        pop hl
        jr c,.done
        ld hl,8192
        jr .done
.zero:  ld hl,0
.done:  ld (OB_F),hl
        ld c,100
        call MULK_DIVQ
        ld hl,(DIVQ)
        ld de,4096
        add hl,de
        ld (DIVQ),hl
        jr nc,.nc
        ld hl,DIVQ+2
        inc (hl)
.nc:    ld de,8192
        call DIV32_16
        ld a,(DIVQ)
        cp 101
        jr c,.pc
        ld a,100
.pc:    ld (OB_PCT),a
        xor a
        ld (OB_PCT+1),a
        ld a,(OB_PCT)
        ret

; OB_SHL: DIVQ <<= B
OB_SHL:
        ld ix,DIVQ
.l:     sla (ix+0)
        rl (ix+1)
        rl (ix+2)
        rl (ix+3)
        djnz .l
        ret

; OB_DIVR: In HL = value, B = shift. Out HL = (value << B) / R  (R = OB_R)
OB_DIVR:
        ld (DIVQ),hl
        ld hl,0
        ld (DIVQ+2),hl
        call OB_SHL
        ld de,(OB_R)
        call DIV32_16
        ld hl,(DIVQ)
        ret

; OB_RHO2: HL = (r/R)^2 in Q13 (rho = r*2^14/R, then MULQ15)
OB_RHO2:
        ld hl,(OB_M)
        ld b,14
        call OB_DIVR
        ld d,h
        ld e,l
        jp MULQ15

; OB_X: In HL -> 4-byte signed N, DE = denominator (r or R). Out HL = signed Q15 x = N / (2 d den), clamped to +-32767.
; Steps: Q = (|N| << 6) / d ; x = (Q << 8) / den.
OB_X:
        push de
        ld de,DIVQ
        ld bc,4
        ldir
        ld a,(DIVQ+3)
        and $80
        ld (OB_SG),a
        jr z,.pp
        ld hl,0
        ld de,(DIVQ)
        or a
        sbc hl,de
        ld (DIVQ),hl
        ld hl,0
        ld de,(DIVQ+2)
        sbc hl,de
        ld (DIVQ+2),hl
.pp:    ld b,6
        call OB_SHL
        ld de,(OB_D)
        call DIV32_16
        ld a,(DIVQ+2)
        ld (DIVQ+3),a
        ld a,(DIVQ+1)
        ld (DIVQ+2),a
        ld a,(DIVQ)
        ld (DIVQ+1),a
        xor a
        ld (DIVQ),a
        pop de
        call DIV32_16
        ld hl,(DIVQ+2)
        ld a,h
        or l
        jr nz,.cl
        ld hl,(DIVQ)
        bit 7,h
        jr z,.sg
.cl:    ld hl,32767
.sg:    ld a,(OB_SG)
        or a
        ret z
        ex de,hl
        ld hl,0
        or a
        sbc hl,de
        ret

; ---------------------------------------------------------------- elapsed time and on-screen display
; DIV32_16: DIVQ (4 bytes) := DIVQ / DE; HL = remainder.  DE must be below 32768.  Clobbers AF, B, HL, IX.
DIV32_16:
        ld ix,DIVQ
        ld hl,0
        ld b,32
.lp:    sla (ix+0)
        rl (ix+1)
        rl (ix+2)
        rl (ix+3)                       ; dividend bit 31 -> carry
        adc hl,hl                       ; remainder = remainder*2 + that bit
        or a
        sbc hl,de
        jr nc,.sub
        add hl,de                       ; remainder < divisor: undo
        djnz .lp
        ret
.sub:   set 0,(ix+0)                    ; quotient bit = 1 (it shifts up with the dividend)
        djnz .lp
        ret

; CALC_ELAPSED: from T_STATE, SIGN (1 = before the anchor), DAYS_ABS = |T - T_ANCHOR| div 1440,
;               YEARS_ABS = DAYS_ABS * 33 div 12053  (12053/33 = 365 + 8/33 days, the framework's solar year)
CALC_ELAPSED:
        ld hl,T_STATE
        ld de,DIVQ
        ld bc,4
        ldir
        ld a,(DIVQ+3)
        xor $80                         ; T - 2^31 as a signed 32-bit number
        ld (DIVQ+3),a
        rlca
        and 1
        ld (SIGN),a
        jr z,.pos
        ld hl,DIVQ                      ; negative: DIVQ := 0 - DIVQ
        xor a
        sub (hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
        inc hl
        ld a,0
        sbc a,(hl)
        ld (hl),a
.pos:   ld de,1440
        call DIV32_16                   ; DIVQ = whole days
        ld hl,DIVQ
        ld de,DAYS_ABS
        ld bc,4
        ldir
        ld ix,DIVQ                      ; DIVQ := days * 33 = days*32 + days
        ld b,5
.sh:    sla (ix+0)
        rl (ix+1)
        rl (ix+2)
        rl (ix+3)
        djnz .sh
        ld hl,DAYS_ABS
        ld a,(DIVQ)   : add a,(hl)  : ld (DIVQ),a
        inc hl
        ld a,(DIVQ+1) : adc a,(hl)  : ld (DIVQ+1),a
        inc hl
        ld a,(DIVQ+2) : adc a,(hl)  : ld (DIVQ+2),a
        inc hl
        ld a,(DIVQ+3) : adc a,(hl)  : ld (DIVQ+3),a
        ld de,12053
        call DIV32_16
        ld hl,DIVQ
        ld de,YEARS_ABS
        ld bc,4
        ldir
        ret
; ============================== (was engine_core.asm) ==============================
; ============================================================
; ZX Spectrum Next World-Time / Calendar Engine
; File: engine_core.asm
; Assembler: SjASMPlus
;
; Include this file from a host program after its DEVICE and ORG
; directives. This file contains engine constants and executable code only.
; Include engine_state.asm before this file to define the state
; addresses in the dedicated $6000-$7FFF MMU window. It does not
; define a program entry point or emit an executable.
;
; Public API:
;   Engine_Init
;   Clock_SetTime / Clock_GetTime
;   Clock_AdvanceOne / Clock_AdvanceBy / Clock_SubtractBy
;   Clock_SetPaused / Clock_SetRate / Clock_Tick
;   Calendar_Init / Calendar_Recalculate
;   Calendar_GetDate / Calendar_GetTime
;
; Engine state/workspace is shared and routines are non-reentrant.
; ============================================================

MAX_LOCATIONS          EQU 16
MAX_EVENTS             EQU 32

; Default calendar configuration (preserved from the original engine).
CAL_DEFAULT_DAYS_PER_MONTH  EQU 30
CAL_DEFAULT_MONTHS_PER_YEAR EQU 12
CAL_DEFAULT_MINUTES_PER_DAY EQU 1440

LOCATION_RECORD_SIZE   EQU 4
EVENT_RECORD_SIZE      EQU 8

; Clock flags
CLOCK_FLAG_PAUSED      EQU %00000001

; Status codes
STATUS_OK              EQU 0
STATUS_ERROR           EQU 1

; ============================================================
; WORLD ENGINE — CORE CODE
; ============================================================
; Public API:
;   Engine_Init
;   Clock_SetTime / Clock_GetTime
;   Clock_AdvanceOne / Clock_AdvanceBy / Clock_SubtractBy
;   Clock_SetPaused / Clock_SetRate / Clock_Tick
;   Calendar_Init / Calendar_Recalculate
;   Calendar_GetDate / Calendar_GetTime
;
; Internal helpers remain adjacent to the algorithms that use them.
; Clock and calendar algorithms are unchanged in this pass.
; ============================================================

; ------------------------------------------------------------
; Engine_Init
;
; Initialises all engine state and clears the tables.
;
; Input:  None
; Output: A = STATUS_OK, carry clear
; Clobbers: AF, BC, DE, HL
; ------------------------------------------------------------

Engine_Init:

        ; Clear the complete banked state/workspace block. The host
        ; must call Engine_MapState before Engine_Init.
        LD HL,ENGINE_STATE_BASE
        LD DE,ENGINE_STATE_BASE+1
        LD BC,ENGINE_STATE_SIZE-1
        LD (HL),0
        LDIR

        ; Default clock rate: 1/1.
        LD HL,1
        LD (CLOCK_RATE_NUM),HL
        LD (CLOCK_RATE_DEN),HL

        ; Initialise the calendar configuration.
        CALL Calendar_Init

        ; Return success.
        XOR A
        RET

; ==================================================
; WORLD ENGINE — CLOCK API
; ==================================================
;
; Time representation:
;   WORLD_TIME is an unsigned 32-bit integer.
;   Units are world minutes since the configured
;   epoch. Bytes are stored little-endian.
;
; Clock configuration:
;   CLOCK_RATE_NUM       16-bit rate numerator
;   CLOCK_RATE_DEN       16-bit rate denominator
;   CLOCK_REMAINDER      Fractional remainder
;   CLOCK_FLAGS          Bit 0 = paused
;
; --------------------------------------------------
; Engine_Init
; --------------------------------------------------
; Initialises engine state and clears tables.
; Call once during startup before using the API.
;
; --------------------------------------------------
; Clock_SetTime
; --------------------------------------------------
; Input:  HL -> four-byte time value
; Output: A=0, carry clear
; Clobbers: AF, BC, DE, HL
;
; --------------------------------------------------
; Clock_GetTime
; --------------------------------------------------
; Input:  HL -> four-byte destination buffer
; Output: A=0, carry clear
; Clobbers: AF, BC, DE, HL
;
; --------------------------------------------------
; Clock_AdvanceOne
; --------------------------------------------------
; Advances world time by one minute.
; Output: A=0 success; A=2 overflow.
; Carry clear on success, set on error.
;
; --------------------------------------------------
; Clock_AdvanceBy
; --------------------------------------------------
; Input:  HL -> four-byte unsigned minute count
; Output: A=0 success; A=2 overflow.
; Carry clear on success, set on error.
; WORLD_TIME is unchanged on overflow.
; Clobbers: AF, BC, DE, HL, IX
;
; --------------------------------------------------
; Clock_SubtractBy
; --------------------------------------------------
; Input:  HL -> four-byte unsigned minute count
; Output: A=0 success; A=1 underflow.
; Carry clear on success, set on error.
; WORLD_TIME is unchanged on underflow.
; Clobbers: AF, BC, DE, HL
;
; --------------------------------------------------
; Clock_SetPaused
; --------------------------------------------------
; Input:  A=0 running, A=1 paused
; Output: A=0 success; A=1 invalid input.
; Carry clear on success, set on error.
; Clobbers: AF, B
;
; --------------------------------------------------
; Clock_SetRate
; --------------------------------------------------
; Input:  HL -> four-byte rate block:
;         bytes 0-1 = numerator (16-bit LE)
;         bytes 2-3 = denominator (16-bit LE)
; Output: A=0 success; A=1 zero denominator.
; Carry clear on success, set on error.
; A zero numerator is valid.
; Invalid input leaves the old rate unchanged.
; Clobbers: AF, BC, DE, HL
;
; --------------------------------------------------
; Clock_Tick
; --------------------------------------------------
; Input:  HL -> 16-bit elapsed real-world minutes
; Applies configured rate and preserves fractional
; progress between calls. Does nothing when paused.
;
; Output: A=0 success or paused
;         A=1 invalid rate
;         A=2 world-time overflow
; Carry clear on success, set on error.
; Clobbers: AF, BC, DE, HL, IX
;
; --------------------------------------------------
; General conventions
; --------------------------------------------------
; Multi-byte values are little-endian.
; Public routines document their input and output.
; A=0 with carry clear indicates success.
; Non-zero A with carry set indicates an error.
; ==================================================


; CLOCK SUBROUTINES 

; Clock_SetTime
;
; Copies a 32-bit absolute time into WORLD_TIME.
;
; Input:  HL -> four-byte source value
; Output: A = STATUS_OK, carry clear
; Clobbers: AF, BC, DE, HL
Clock_SetTime:

        LD DE, WORLD_TIME
        LD BC, 4
        LDIR

        XOR A
        RET

; Clock_GetTime
;
; Copies WORLD_TIME into a four-byte destination.
;
; Input:  HL -> four-byte destination buffer
; Output: A = STATUS_OK, carry clear
; Clobbers: AF, BC, DE, HL
Clock_GetTime:

        LD DE, WORLD_TIME
        EX DE, HL

        ; HL -> WORLD_TIME, DE -> destination.
        LD BC, 4
        LDIR

        XOR A
        RET


; --------------------------------------------------
; Clock_AdvanceOne
;
; Advances WORLD_TIME by one minute.
;
; Output:
;   A = 0, carry clear: success
;   A = 2, carry set:   overflow
;
; Preserves WORLD_TIME on overflow.
;
; Clobbers: AF, HL
; --------------------------------------------------

Clock_AdvanceOne:

        ; Check whether WORLD_TIME is already $FFFFFFFF.

        LD HL,WORLD_TIME

        LD A,(HL)
        CP $FF
        JR NZ,Clock_AdvanceOne_Increment

        INC HL
        LD A,(HL)
        CP $FF
        JR NZ,Clock_AdvanceOne_Increment

        INC HL
        LD A,(HL)
        CP $FF
        JR NZ,Clock_AdvanceOne_Increment

        INC HL
        LD A,(HL)
        CP $FF
        JR Z,Clock_AdvanceOne_Overflow


Clock_AdvanceOne_Increment:

        ; Increment the 32-bit value.

        LD HL,WORLD_TIME

        INC (HL)
        JR NZ,Clock_AdvanceOne_Done

        INC HL
        INC (HL)
        JR NZ,Clock_AdvanceOne_Done

        INC HL
        INC (HL)
        JR NZ,Clock_AdvanceOne_Done

        INC HL
        INC (HL)


Clock_AdvanceOne_Done:

        XOR A
        RET


Clock_AdvanceOne_Overflow:

        LD A,2
        SCF
        RET

; --------------------------------------------------
; Clock_AdvanceBy
;
; Input:
;   HL -> four-byte unsigned minute count
;
; Output:
;   A = 0, carry clear: success
;   A = 2, carry set:   overflow
;
; Preserves WORLD_TIME on overflow.
; --------------------------------------------------

Clock_AdvanceBy:
        ; Calculate proposed time in temporary storage.
        LD DE,WORLD_TIME
        LD IX,SUBTRACT_TEMP
        LD B,4
        OR A                   ; Clear carry

Clock_AdvanceBy_Loop:
        LD A,(DE)
        ADC A,(HL)
        LD (IX+0),A
        INC DE
        INC HL
        INC IX
        DJNZ Clock_AdvanceBy_Loop

        ; Reject a result requiring more than 32 bits.
        JR C,Clock_AdvanceBy_Overflow

        ; Commit the result.
        LD HL,SUBTRACT_TEMP
        LD DE,WORLD_TIME
        LD BC,4
        LDIR

        XOR A
        RET

Clock_AdvanceBy_Overflow:
        LD A,2
        SCF
        RET


; --------------------------------------------------
; Clock_SubtractBy
;
; Input:
;   HL -> four-byte unsigned amount to subtract
;
; Output:
;   A = 0, carry clear: success
;   A = 1, carry set:   underflow
;
; Clobbers: AF, BC, DE, HL
; Preserves: IX, WORLD_TIME on underflow
; --------------------------------------------------

Clock_SubtractBy:
        ; Copy WORLD_TIME into temporary storage.
        LD DE, SUBTRACT_TEMP
        LD BC, 4
        PUSH HL
        LD HL, WORLD_TIME
        LDIR
        POP HL

        ; Subtract the requested amount from the copy.
        LD DE, SUBTRACT_TEMP
        LD B, 4
        OR A

Clock_SubtractLoop:
        LD A, (DE)
        SBC A, (HL)
        LD (DE), A

        INC DE
        INC HL
        DJNZ Clock_SubtractLoop

        ; Borrow means the result was negative.
        JR C, Clock_SubtractError

        ; Commit the valid result to WORLD_TIME.
        LD HL, SUBTRACT_TEMP
        LD DE, WORLD_TIME
        LD BC, 4
        LDIR

        XOR A
        RET

Clock_SubtractError:
        LD A, 1
        SCF
        RET


; --------------------------------------------------
; Clock_SetPaused
;
; Input:
;   A = 0: running
;   A = 1: paused
;
; Output:
;   A = 0, carry clear: success
;   A = 1, carry set:   invalid input
;
; Clobbers: AF, B
; Preserves: BC's other registers, DE, HL, IX
; Updates only bit 0 of CLOCK_FLAGS.
; --------------------------------------------------

Clock_SetPaused:
        CP 2
        JR NC, Clock_PauseError

        LD B, A
        LD A, (CLOCK_FLAGS)
        AND $FE
        OR B
        LD (CLOCK_FLAGS), A

        XOR A
        RET

Clock_PauseError:
        LD A, 1
        SCF
        RET


; Clock_SetRate
; Input: HL = address of four-byte rate block
;        [HL+0..1] = numerator
;        [HL+2..3] = denominator
; Output: A = 0, carry clear on success
;         A = 1, carry set if denominator is zero
; Clobbers: AF, BC, DE, HL

; ------------------------------------------------------------
; Clock_SetRate
;
; Input: HL -> four-byte rate block
;        Bytes 0-1 = numerator (16-bit LE)
;        Bytes 2-3 = denominator (16-bit LE)
;
; Behaviour:
;   - Rejects a zero denominator.
;   - Preserves CLOCK_REMAINDER if denominator is unchanged.
;   - Clears CLOCK_REMAINDER if denominator changes.
;
; Output: A=0, carry clear on success
;         A=1, carry set on error
; ------------------------------------------------------------

Clock_SetRate:

        ; Validate the new denominator.
        PUSH HL
        INC HL
        INC HL

        LD A,(HL)
        INC HL
        OR (HL)

        JR Z,Clock_RateError

        POP HL

        ; Compare new denominator with current denominator.
        PUSH HL
        INC HL
        INC HL

        LD B,(HL)
        INC HL
        LD C,(HL)

        LD A,(CLOCK_RATE_DEN)
        CP B
        JR NZ,Clock_RateDenominatorChanged

        LD A,(CLOCK_RATE_DEN+1)
        CP C
        JR NZ,Clock_RateDenominatorChanged

        ; Denominator unchanged: preserve remainder.
        XOR A
        JR Clock_RateCopy

Clock_RateDenominatorChanged:

        ; Denominator changed: clear remainder after copying.
        LD A,1

Clock_RateCopy:

        POP HL

        ; Install the new rate.
        LD DE,CLOCK_RATE_NUM
        LD BC,4
        LDIR

        ; A=1 means the denominator changed.
        OR A
        JR Z,Clock_RateSuccess

        ; Clear the fractional remainder.
        XOR A
        LD (CLOCK_REMAINDER),A
        LD (CLOCK_REMAINDER+1),A
        LD (CLOCK_REMAINDER+2),A
        LD (CLOCK_REMAINDER+3),A

Clock_RateSuccess:

        XOR A
        RET

Clock_RateError:

        POP HL
        LD A,1
        SCF
        RET

; ------------------------------------------------------------
; Clock_Multiply16
;
; Input:
;   HL -> 16-bit elapsed value
;   DE -> 16-bit multiplier
;   TICK_PRODUCT receives the 32-bit result
;
; Output:
;   A = 0, carry clear
;
; Clobbers: AF, BC, DE, HL
; ------------------------------------------------------------

Clock_Multiply16:
        ; Copy elapsed into the 32-bit multiplicand.
        LD A,(HL)
        LD (MUL_MULTIPLICAND),A
        INC HL
        LD A,(HL)
        LD (MUL_MULTIPLICAND+1),A

        XOR A
        LD (MUL_MULTIPLICAND+2),A
        LD (MUL_MULTIPLICAND+3),A

        ; Copy multiplier.
        LD A,E
        LD (MUL_MULTIPLIER),A
        LD A,D
        LD (MUL_MULTIPLIER+1),A

        ; Clear product.
        LD HL,TICK_PRODUCT
        LD (HL),0
        INC HL
        LD (HL),0
        INC HL
        LD (HL),0
        INC HL
        LD (HL),0

        LD B,16

Clock_MulLoop:
        LD A,(MUL_MULTIPLIER)
        AND 1
        JR Z,Clock_MulShift

        PUSH BC
        LD HL,TICK_PRODUCT
        LD DE,MUL_MULTIPLICAND
        LD C,4
        OR A

Clock_MulAdd:
        LD A,(HL)
        LD B,A
        LD A,(DE)
        ADC A,B
        LD (HL),A
        INC HL
        INC DE
        DEC C
        JR NZ,Clock_MulAdd
        POP BC

Clock_MulShift:
        LD HL,MUL_MULTIPLICAND
        SLA (HL)
        INC HL
        RL (HL)
        INC HL
        RL (HL)
        INC HL
        RL (HL)

        LD HL,MUL_MULTIPLIER+1
        SRL (HL)
        DEC HL
        RR (HL)

        DJNZ Clock_MulLoop

        XOR A
        RET


; ------------------------------------------------------------
; Clock_AddRemainder
;
; Adds the saved fractional remainder to TICK_PRODUCT.
;
; Input:
;   TICK_PRODUCT      = 32-bit product
;   CLOCK_REMAINDER   = saved fraction (low 2 bytes)
;
; Output:
;   TICK_PRODUCT      = product + saved fraction
;   A = 0, carry clear
;
; Clobbers: AF, B, HL
; ------------------------------------------------------------

Clock_AddRemainder:
        LD HL,TICK_PRODUCT

        LD A,(HL)
        LD B,A
        LD A,(CLOCK_REMAINDER)
        ADD A,B
        LD (HL),A

        INC HL
        LD A,(HL)
        LD B,A
        LD A,(CLOCK_REMAINDER+1)
        ADC A,B
        LD (HL),A

        INC HL
        LD A,(HL)
        ADC A,0
        LD (HL),A

        INC HL
        LD A,(HL)
        ADC A,0
        LD (HL),A

        XOR A
        RET


; --------------------------------------------------
; Clock_Tick
;
; Input:
;   HL -> elapsed real-world minutes (16-bit)
;
; Behaviour:
;   Applies the configured clock rate.
;   Preserves fractional minutes between calls.
;   Does nothing when paused.
;
; Output:
;   A = 0, carry clear: success or paused
;   A = 1, carry set:   invalid rate
;   A = 2, carry set:   world-time overflow
; --------------------------------------------------

Clock_Tick:
        ; If paused, do nothing.
        LD A,(CLOCK_FLAGS)
        AND CLOCK_FLAG_PAUSED
        JR NZ,Clock_Tick_Done

        ; A zero denominator is invalid.
        LD A,(CLOCK_RATE_DEN)
        LD B,A
        LD A,(CLOCK_RATE_DEN+1)
        OR B
        JR Z,Clock_Tick_Error

        ; Multiply elapsed minutes by rate numerator.
        LD DE,(CLOCK_RATE_NUM)
        CALL Clock_Multiply16

        ; Add the fractional remainder from the last tick.
        CALL Clock_AddRemainder

        ; Divide by the rate denominator.
        CALL Clock_DivideProduct
        RET C
        
        ; Calculate proposed time in temporary storage.
        LD HL,WORLD_TIME
        LD DE,TICK_QUOTIENT
        LD IX,SUBTRACT_TEMP
        LD B,4
        OR A

Clock_Tick_AddLoop:
        LD A,(DE)
        ADC A,(HL)
        LD (IX+0),A
        INC HL
        INC DE
        INC IX
        DJNZ Clock_Tick_AddLoop

        ; Carry means the 32-bit addition overflowed.
        JR C,Clock_Tick_Overflow

        ; Commit the proposed time only if it fits.
        LD HL,SUBTRACT_TEMP
        LD DE,WORLD_TIME
        LD BC,4
        LDIR
        
        ; Save the new fractional remainder.
        LD HL,TICK_REMAINDER
        LD DE,CLOCK_REMAINDER
        LD BC,2
        LDIR

        ; Clear the unused upper two bytes.
        XOR A
        LD (CLOCK_REMAINDER+2),A
        LD (CLOCK_REMAINDER+3),A

        ; Continue to Clock_Tick_Done below.


Clock_Tick_Done:
        XOR A
        RET

Clock_Tick_Overflow:
        LD A,2
        SCF
        RET
Clock_Tick_Error:
        LD A,1
        SCF
        RET

; ------------------------------------------------------------
; Clock_DivideProduct
;
; Divides TICK_PRODUCT by CLOCK_RATE_DEN.
;
; Output:
;   TICK_QUOTIENT  = 32-bit quotient
;   TICK_REMAINDER = 16-bit remainder
;   A = 0, carry clear on success
;   A = 1, carry set if divisor is zero
;
; Clobbers: AF, BC, DE, HL
; ------------------------------------------------------------

Clock_DivideProduct:
        ; Reject a zero denominator.
        LD A,(CLOCK_RATE_DEN)
        LD B,A
        LD A,(CLOCK_RATE_DEN+1)
        OR B
        JP Z,Clock_DivideError

        ; Copy product into the quotient workspace.
        LD HL,TICK_PRODUCT
        LD DE,TICK_QUOTIENT
        LD BC,4
        LDIR

        ; Clear the three-byte working remainder.
        XOR A
        LD (DIV_REMAINDER),A
        LD (DIV_REMAINDER+1),A
        LD (DIV_REMAINDER+2),A

        ; Process all 32 bits.
        LD A,32
        LD (DIV_COUNT),A

Clock_DivideLoop:
        ; Shift quotient workspace left.
        LD HL,TICK_QUOTIENT
        SLA (HL)
        INC HL
        RL (HL)
        INC HL
        RL (HL)
        INC HL
        RL (HL)

        ; Save the outgoing top bit.
        LD A,0
        ADC A,0
        LD (DIV_BIT),A

        ; Shift working remainder left.
        LD HL,DIV_REMAINDER
        SLA (HL)
        INC HL
        RL (HL)
        INC HL
        RL (HL)

        ; Insert next dividend bit.
        LD A,(DIV_BIT)
        OR A
        JR Z,Clock_DivideCompare

        LD HL,DIV_REMAINDER
        INC (HL)

Clock_DivideCompare:
        ; A non-zero third byte guarantees remainder >= divisor.
        LD A,(DIV_REMAINDER+2)
        OR A
        JR NZ,Clock_DivideSubtract

        ; Compare high bytes.
        LD A,(DIV_REMAINDER+1)
        LD B,A
        LD A,(CLOCK_RATE_DEN+1)
        LD C,A
        LD A,B
        CP C
        JR C,Clock_DivideNext
        JR NZ,Clock_DivideSubtract

        ; High bytes equal: compare low bytes.
        LD A,(DIV_REMAINDER)
        LD B,A
        LD A,(CLOCK_RATE_DEN)
        LD C,A
        LD A,B
        CP C
        JR C,Clock_DivideNext

Clock_DivideSubtract:
        ; Subtract divisor from the working remainder.
        LD A,(DIV_REMAINDER)
        LD B,A
        LD A,(CLOCK_RATE_DEN)
        LD C,A
        LD A,B
        SUB C
        LD (DIV_REMAINDER),A

        LD A,(DIV_REMAINDER+1)
        LD B,A
        LD A,(CLOCK_RATE_DEN+1)
        LD C,A
        LD A,B
        SBC A,C
        LD (DIV_REMAINDER+1),A

        LD A,(DIV_REMAINDER+2)
        SBC A,0
        LD (DIV_REMAINDER+2),A

        ; Set the lowest quotient bit.
        LD HL,TICK_QUOTIENT
        INC (HL)

Clock_DivideNext:
        LD A,(DIV_COUNT)
        DEC A
        LD (DIV_COUNT),A
        JP NZ,Clock_DivideLoop

        ; Save the 16-bit remainder.
        LD HL,DIV_REMAINDER
        LD DE,TICK_REMAINDER
        LD BC,2
        LDIR

        XOR A
        RET

Clock_DivideError:
        LD A,1
        SCF
        RET


; --------------------------------------------------
; Calendar_Init
;
; Installs the default calendar and calculates
; its cached interval lengths.
;
; Output:
;   A=0, carry clear: success
;   A=1, carry set:   invalid configuration
;
; Clobbers: AF, BC, DE, HL
; --------------------------------------------------

Calendar_Init:
        LD A,CAL_DEFAULT_DAYS_PER_MONTH
        LD (CAL_DAYS_PER_MONTH),A

        LD A,CAL_DEFAULT_MONTHS_PER_YEAR
        LD (CAL_MONTHS_PER_YEAR),A

        LD HL,CAL_DEFAULT_MINUTES_PER_DAY
        LD (CAL_MINUTES_PER_DAY),HL

        CALL Calendar_Recalculate


        RET


; --------------------------------------------------
; Calendar_Recalculate
;
; Calculates:
;   CAL_DAY_MINUTES_32 = minutes per day
;   CAL_MINUTES_PER_MONTH = days * minutes per day
;   CAL_MINUTES_PER_YEAR = months * minutes per month
;
; Rejects zero days/month, zero months/year,
; or zero minutes/day.
;
; Output:
;   A=0, carry clear: success
;   A=1, carry set:   invalid configuration
;
; Clobbers: AF, BC, DE, HL
; --------------------------------------------------

Calendar_Recalculate:
        ; Validate days per month.
        LD A,(CAL_DAYS_PER_MONTH)
        OR A
        JR Z,Calendar_Recalculate_Error

        ; Validate months per year.
        LD A,(CAL_MONTHS_PER_YEAR)
        OR A
        JR Z,Calendar_Recalculate_Error

        ; Validate minutes per day.
        LD HL,(CAL_MINUTES_PER_DAY)
        LD A,H
        OR L
        JR Z,Calendar_Recalculate_Error

        ; Expand the 16-bit day length to 32 bits.
        LD (CAL_DAY_MINUTES_32),HL
        XOR A
        LD (CAL_DAY_MINUTES_32+2),A
        LD (CAL_DAY_MINUTES_32+3),A

        ; Clear the month-length accumulator.
        LD HL,CAL_MINUTES_PER_MONTH
        LD B,4
        XOR A

Calendar_ClearMonth:
        LD (HL),A
        INC HL
        DJNZ Calendar_ClearMonth

        ; Add one day length for each day in a month.
        LD A,(CAL_DAYS_PER_MONTH)
        LD (CAL_CALC_COUNT),A

Calendar_MonthCalcLoop:
        LD A,(CAL_CALC_COUNT)
        OR A
        JR Z,Calendar_MonthCalcDone

        LD HL,CAL_DAY_MINUTES_32
        LD DE,CAL_MINUTES_PER_MONTH
        CALL Calendar_Add32
        JR C,Calendar_Recalculate_Error

        LD A,(CAL_CALC_COUNT)
        DEC A
        LD (CAL_CALC_COUNT),A
        JR Calendar_MonthCalcLoop

Calendar_MonthCalcDone:
        ; Clear the year-length accumulator.
        LD HL,CAL_MINUTES_PER_YEAR
        LD B,4
        XOR A

Calendar_ClearYear:
        LD (HL),A
        INC HL
        DJNZ Calendar_ClearYear

        ; Add one month length for each month in a year.
        LD A,(CAL_MONTHS_PER_YEAR)
        LD (CAL_CALC_COUNT),A

Calendar_YearCalcLoop:
        LD A,(CAL_CALC_COUNT)
        OR A
        JR Z,Calendar_YearCalcDone

        LD HL,CAL_MINUTES_PER_MONTH
        LD DE,CAL_MINUTES_PER_YEAR
        CALL Calendar_Add32
        JR C,Calendar_Recalculate_Error

        LD A,(CAL_CALC_COUNT)
        DEC A
        LD (CAL_CALC_COUNT),A
        JR Calendar_YearCalcLoop

Calendar_YearCalcDone:
        XOR A
        RET


; --------------------------------------------------
; Calendar_Add32
;
; Adds the unsigned 32-bit value at HL to the
; unsigned 32-bit value at DE.
;
; Output:
;   Carry clear: addition succeeded
;   Carry set:   overflow
;
; Clobbers: AF, B, DE, HL
; --------------------------------------------------

Calendar_Add32:
        OR A
        LD B,4

Calendar_Add32_Loop:
        LD A,(DE)
        ADC A,(HL)
        LD (DE),A
        INC HL
        INC DE
        DJNZ Calendar_Add32_Loop
        RET


Calendar_Recalculate_Error:
        LD A,1
        SCF
        RET

; Performance note:
;   Conversion uses repeated year-by-year processing.
;   Execution time increases with the number of years
;   represented by WORLD_TIME. Extremely short
;   configured years can therefore make conversion
;   slow. This is intended for conventional calendar
;   configurations.

Calendar_GetDate:
        ; Copy WORLD_TIME into working storage.
        LD HL,WORLD_TIME
        LD DE,CAL_WORK_TIME
        LD BC,4
        LDIR

        ; Initialise the output date.
        LD A,1
        LD (CAL_YEAR),A
        XOR A
        LD (CAL_YEAR+1),A
        LD (CAL_YEAR+2),A
        LD (CAL_YEAR+3),A

        LD A,1
        LD (CAL_MONTH),A
        LD (CAL_DAY),A

        ; Remove complete years.
Calendar_YearLoop:
        LD HL,CAL_MINUTES_PER_YEAR
        CALL Calendar_SubtractIfPossible
        JR C,Calendar_YearDone

        ; Increment the 32-bit year counter.
        LD HL,CAL_YEAR
        INC (HL)
        JR NZ,Calendar_YearLoop
        INC HL
        INC (HL)
        JR NZ,Calendar_YearLoop
        INC HL
        INC (HL)
        JR NZ,Calendar_YearLoop
        INC HL
        INC (HL)
        JR Calendar_YearLoop

Calendar_YearDone:
        ; Remove complete months.
Calendar_MonthLoop:
        LD HL,CAL_MINUTES_PER_MONTH
        CALL Calendar_SubtractIfPossible
        JR C,Calendar_MonthDone

        LD A,(CAL_MONTH)
        INC A
        LD (CAL_MONTH),A
        JR Calendar_MonthLoop

Calendar_MonthDone:
        ; Remove complete days.
Calendar_DayLoop:
        LD HL,CAL_DAY_MINUTES_32
        CALL Calendar_SubtractIfPossible
        JR C,Calendar_DayDone

        LD A,(CAL_DAY)
        INC A
        LD (CAL_DAY),A
        JR Calendar_DayLoop

Calendar_DayDone:
        ; The remainder is the minute of the day.
        LD HL,CAL_WORK_TIME
        LD DE,CAL_MINUTE_OF_DAY
        LD BC,2
        LDIR

        XOR A
        RET


; --------------------------------------------------
; Calendar_SubtractIfPossible
;
; Input:
;   HL -> four-byte unsigned interval
;
; Attempts:
;   CAL_WORK_TIME = CAL_WORK_TIME - interval
;
; Output:
;   Carry clear: subtraction succeeded and committed
;   Carry set:   subtraction would underflow
;                CAL_WORK_TIME remains unchanged
;
; Clobbers: AF, BC, DE, HL
; --------------------------------------------------


Calendar_SubtractIfPossible:
        ; Preserve the interval pointer while copying
        ; CAL_WORK_TIME to CAL_CANDIDATE.
        PUSH HL
        LD HL,CAL_WORK_TIME
        LD DE,CAL_CANDIDATE
        LD BC,4
        LDIR
        POP HL

        ; Subtract interval from candidate.
        LD DE,CAL_CANDIDATE
        LD B,4
        OR A

Calendar_SubtractLoop:
        LD A,(DE)
        SBC A,(HL)
        LD (DE),A
        INC DE
        INC HL
        DJNZ Calendar_SubtractLoop

        ; A final borrow means underflow.
        JR C,Calendar_SubtractFailed

        ; Commit candidate to working time.
        LD HL,CAL_CANDIDATE
        LD DE,CAL_WORK_TIME
        LD BC,4
        LDIR

        OR A
        RET

Calendar_SubtractFailed:
        SCF
        RET


; --------------------------------------------------
; Calendar_GetTime
;
; Converts calendar fields into WORLD_TIME.
;
; Input:
;   CAL_YEAR            32-bit, starting at 1
;   CAL_MONTH           1..CAL_MONTHS_PER_YEAR
;   CAL_DAY             1..CAL_DAYS_PER_MONTH
;   CAL_MINUTE_OF_DAY   0..CAL_MINUTES_PER_DAY-1
;
; Requires:
;   Calendar_Init or Calendar_Recalculate must
;   have completed successfully.
;
;   Calendar configuration must not have changed
;   since the last successful recalculation.
;
; Return:
;   A=0, carry clear: success
;   A=1, carry set:   invalid date or overflow
;
;   WORLD_TIME is modified only on success.
;
; Notes:
;   Uses repeated addition. Execution time
;   increases with the supplied year.
;
; Clobbers: AF, BC, DE, HL
; --------------------------------------------------

Calendar_GetTime:
        ; Validate month: 1..CAL_MONTHS_PER_YEAR
        LD A,(CAL_MONTH)
        OR A
        JP Z,Calendar_GetTime_Invalid

        LD B,A
        LD A,(CAL_MONTHS_PER_YEAR)
        CP B
        JP C,Calendar_GetTime_Invalid

        ; Validate day: 1..CAL_DAYS_PER_MONTH
        LD A,(CAL_DAY)
        OR A
        JP Z,Calendar_GetTime_Invalid

        LD B,A
        LD A,(CAL_DAYS_PER_MONTH)
        CP B
        JP C,Calendar_GetTime_Invalid

        ; Validate minute of day is less than
        ; CAL_MINUTES_PER_DAY.
        LD HL,CAL_MINUTE_OF_DAY
        LD DE,CAL_MINUTES_PER_DAY

        ; Compare high bytes first.
        INC HL
        INC DE
        LD A,(DE)
        CP (HL)
        JP C,Calendar_GetTime_Invalid
        JR NZ,Calendar_GetTime_MinutesValid

        ; High bytes equal: compare low bytes.
        DEC HL
        DEC DE
        LD A,(DE)
        CP (HL)
        JP C,Calendar_GetTime_Invalid
        JP Z,Calendar_GetTime_Invalid

Calendar_GetTime_MinutesValid:
        ; Start with a zero timestamp.
        XOR A
        LD (CAL_WORK_TIME),A
        LD (CAL_WORK_TIME+1),A
        LD (CAL_WORK_TIME+2),A
        LD (CAL_WORK_TIME+3),A

        ; Copy year into a working counter.
        LD HL,CAL_YEAR
        LD DE,CAL_YEAR_WORK
        LD BC,4
        LDIR

        ; Subtract one: Year 1 contributes zero complete years.
        LD HL,CAL_YEAR_WORK
        LD A,(HL)
        SUB 1
        LD (HL),A
        INC HL
        LD A,(HL)
        SBC A,0
        LD (HL),A
        INC HL
        LD A,(HL)
        SBC A,0
        LD (HL),A
        INC HL
        LD A,(HL)
        SBC A,0
        LD (HL),A

        ; Add complete years to CAL_WORK_TIME.
Calendar_GetTime_YearLoop:
        ; Stop when CAL_YEAR_WORK is zero.
        LD A,(CAL_YEAR_WORK)
        LD B,A
        LD A,(CAL_YEAR_WORK+1)
        OR B
        LD B,A
        LD A,(CAL_YEAR_WORK+2)
        OR B
        LD B,A
        LD A,(CAL_YEAR_WORK+3)
        OR B
        JR Z,Calendar_GetTime_YearsDone

        ; Add one year's worth of minutes.

        LD HL,CAL_MINUTES_PER_YEAR
        LD DE,CAL_WORK_TIME
        CALL Calendar_Add32
        JP C,Calendar_GetTime_Invalid


        ; Decrement the 32-bit year counter.
        ; A byte that becomes $FF means a borrow from the next byte.
        LD HL,CAL_YEAR_WORK
        DEC (HL)
        LD A,(HL)
        INC A
        JR NZ,Calendar_GetTime_YearLoop
        INC HL
        DEC (HL)
        LD A,(HL)
        INC A
        JR NZ,Calendar_GetTime_YearLoop
        INC HL
        DEC (HL)
        LD A,(HL)
        INC A
        JR NZ,Calendar_GetTime_YearLoop
        INC HL
        DEC (HL)
        JR Calendar_GetTime_YearLoop

Calendar_GetTime_YearsDone:
 
        ; Add complete months before the current month.
        ; Month 1 means zero complete months to add.
        LD A,(CAL_MONTH)
        DEC A
        LD (CAL_CALC_COUNT),A

Calendar_GetTime_MonthLoop:
        LD A,(CAL_CALC_COUNT)
        OR A
        JR Z,Calendar_GetTime_MonthsDone

        ; Add one month's worth of minutes.
        LD HL,CAL_MINUTES_PER_MONTH
        LD DE,CAL_WORK_TIME
        CALL Calendar_Add32
        JR C,Calendar_GetTime_Invalid

        ; Decrement the month counter.
        LD A,(CAL_CALC_COUNT)
        DEC A
        LD (CAL_CALC_COUNT),A
        JR Calendar_GetTime_MonthLoop

Calendar_GetTime_MonthsDone:

        ; Add complete days before the current day.
        ; Day 1 means zero complete days to add.
        LD A,(CAL_DAY)
        DEC A
        LD (CAL_CALC_COUNT),A

Calendar_GetTime_DayLoop:
        LD A,(CAL_CALC_COUNT)
        OR A
        JR Z,Calendar_GetTime_DaysDone

        ; Add one day's worth of minutes.
        LD HL,CAL_DAY_MINUTES_32
        LD DE,CAL_WORK_TIME
        CALL Calendar_Add32
        JP C,Calendar_GetTime_Invalid

        ; Decrement the day counter.
        LD A,(CAL_CALC_COUNT)
        DEC A
        LD (CAL_CALC_COUNT),A
        JR Calendar_GetTime_DayLoop

Calendar_GetTime_DaysDone:


        ; Add minutes elapsed within the current day.
        LD HL,CAL_MINUTE_OF_DAY
        LD E,(HL)
        INC HL
        LD D,(HL)

        ; Add the 16-bit value to CAL_WORK_TIME.
        LD HL,CAL_WORK_TIME
        LD A,(HL)
        ADD A,E
        LD (HL),A
        INC HL
        LD A,(HL)
        ADC A,D
        LD (HL),A
        INC HL
        LD A,(HL)
        ADC A,0
        LD (HL),A
        INC HL
        LD A,(HL)
        ADC A,0
        LD (HL),A
        JR C,Calendar_GetTime_Invalid

        ; Commit calculated time to WORLD_TIME.
        LD HL,CAL_WORK_TIME
        LD DE,WORLD_TIME
        LD BC,4
        LDIR

        XOR A
        RET

Calendar_GetTime_Invalid:
        LD A,1
        SCF
        RET



; ============================== (end of engine_core.asm) ==============================
ENGINE_END:                             ; end of the engine code (must stay below $C000)

; ---------------------------------------------------------------- variables, sky lists and star cache: slot 7 ($E000), fixed
CORE_END:                               ; end of the fixed code (must stay below $C000)

; ---------------------------------------------------------------- variables, sky lists and star cache: slot 7 ($E000), fixed
        ORG $E000
T_STATE:  DS 4                          ; T, minutes, little-endian (T_ANCHOR = $80000000)
PHASE48:  DS 6
SPEED:    DS 1                          ; speed level 0..SPEED_MAX
PAUSED:   DS 1                          ; 1 = paused
KEYS_PREV: DS 1                         ; key mask from the previous frame
DIVQ:       DS 4                        ; dividend in, quotient out (DIV32_16)
DAYS_ABS:   DS 4
YEARS_ABS:  DS 4
SIGN:       DS 1                        ; 1 = T is before the anchor
PRT_ROW:    DS 1
PRT_COL:    DS 1
DISP_CNT:   DS 1
ST_IDX:     DS 1
ST_SH:      DS 1
M_A:        DS 2
M_B:        DS 2
L_K:        DS 2
L_S:        DS 2
L_P:        DS 2
LT_PTR:     DS 2
ACC:        DS 5
CY_ACC:     DS 9
CYC         EQU CY_ACC+6
CY_K:       DS 2
CY_I:       DS 1
CY_B:       DS 1
CY_N:       DS 1
NE_S:       DS 1
NE_K:       DS 2
NE_N:       DS 1
NM_K:       DS 2
TC_TM:      DS 4
TC_SV:      DS 4
PL_IDX:     DS 1
PL_PH:      DS 2
PK_L:       DS 2
PK_P:       DS 2
PK_RA:      DS 2
AT_X:       DS 2
AT_Y:       DS 2
AT_AX:      DS 2
AT_AY:      DS 2
AT_F:       DS 1
PG_LAM:     DS 2
PG_R:       DS 2
PG_S:       DS 2
PG_X:       DS 2
PG_Y:       DS 2
PG_TH:      DS 2
PG_D:       DS 2
PG_INC:     DS 2
SP_I:       DS 1
SP_LAT:     DS 2
SK_L:       DS 2
SK_B:       DS 2
SK_SB:      DS 2
SK_CB:      DS 2
SK_BB:      DS 2
SK_X:       DS 2                        ; SK_X, SK_Y, SK_Z must stay together
SK_Y:       DS 2
SK_Z:       DS 2
SG_TH:      DS 2
SG_C:       DS 2
SG_S:       DS 2
SG_U:       DS 2
SG_E:       DS 2
SG_N:       DS 2
SG_ALT:     DS 2
SG_AZ:      DS 2
RS_FLAG:    DS 2                        ; RS_FLAG, RS_RISE, RS_SET must stay together
RS_RISE:    DS 2
RS_SET:     DS 2
V_LAT:      DS 2                        ; the site: V_LAT .. V_HAOFF must stay together, in this order
V_LON:      DS 2
V_SINLAT:   DS 2
V_COSLAT:   DS 2
V_HAOFF:    DS 4
SITE_HA:    DS 2                        ; SITE_TEST scratch, must follow V_HAOFF
MD_R15:     DS 2                        ; MD_R15, MD_RAT, MD_ER must stay together, in this order
MD_RAT:     DS 2
MD_ER:      DS 2
TP_SEP:     DS 2                        ; TP_SEP, TP_RS, TP_RM must stay together, in this order
TP_RS:      DS 2
TP_RM:      DS 2
TP_ES:      DS 2
TP_NS:      DS 2
TP_US:      DS 2
TP_EM:      DS 2
TP_NM:      DS 2
TP_UM:      DS 2
TP_K:       DS 2
TP_KU:      DS 2
TP_DX:      DS 2
TP_DY:      DS 2
TP_DZ:      DS 2
TP_SS:      DS 4
SQ_N:       DS 4
SQ_X:       DS 2
EM_CLASS:   DS 2                        ; EM_CLASS, EM_MAG must stay together, in this order
EM_MAG:     DS 2
EC_TB:      DS 4                        ; ECL_SITE input: the geocentric true conjunction (T)
EC_CLASS:   DS 2                        ; EC_CLASS .. EC_GMAX (14 bytes) must stay together, in this order
EC_MAG:     DS 2
EC_T1:      DS 2
EC_T2:      DS 2
EC_T3:      DS 2
EC_T4:      DS 2
EC_GMAX:    DS 2
EC_G:       DS 2
EC_D:       DS 2
EC_BEST:    DS 2
EC_BD:      DS 2
EC_LO:      DS 2
EC_HI:      DS 2
EC_MID:     DS 2
EC_N:       DS 1
EC_STEP:    DS 1
EC_PS:      DS 1
EC_MODE:    DS 1
EC_CF:      DS 1
EC_UP:      DS 2                        ; the Sun's up component (signed Q15) at the greatest eclipse
SE_T0:      DS 4                        ; SITE_ECL: the start time
SE_N:       DS 1
ECL_SHOW:   DB 0                        ; 1 = rows 16 to 22 show the eclipse at the site (key E), 0 = rise and set (key R)
ECL_FOUND:  DB 0
EKEY_PREV:  DB 0
ES_SIGN:    DB 0
OB_D:       DS 2
OB_R:       DS 2
OB_M:       DS 2
OB_D2:      DS 4
OB_W:       DS 4
OB_N1:      DS 4
OB_N2:      DS 4
OB_A:       DS 2
OB_B:       DS 2
OB_T2:      DS 2
OB_F:       DS 2                        ; OB_F, OB_PCT must stay together (4 bytes)
OB_PCT:     DS 2
OB_BIG:     DS 1
OB_SG:      DS 1
SM_SAVE:    DS 4
SKY_PG:     DS 1
SKY_I:      DS 2
SKY_ON:     DB 0
SKY_CEN:    DW 32768                    ; view centre azimuth: south
SKY_N:      DB 0
SKY_K:      DB 0
SKY_MAX     EQU 160                     ; list size (entries of 5 bytes)
SKY_LIST:   DS SKY_MAX*5                ; objects on screen: x (2), y, half size, colour
SKY_NEW:    DS SKY_MAX*5                ; objects just worked out
SG_UP:      DS 2
SO_N0:      DS 1
GY_C:       DS 1
GY_O:       DS 1
GY_Y:       DS 1
GY_J:       DS 1
GY_I:       DS 1
GY_B:       DS 1
GY_X:       DS 2
SS_PTR:     DS 2
SS_TAB:     DS 2
SS_N:       DS 2
SKY_NN:     DB 0
SKY_LT:     DS 4                        ; T_STATE at the last draw
SKY_LC:     DW 0                        ; view centre at the last draw
SJ_ALT:     DS 2
SD_X:       DS 2
SD_X0:      DS 2
SD_Y:       DS 1
SD_Y0:      DS 1
SD_C:       DS 1
SD_I:       DS 1
SD_J:       DS 1
SD_N:       DS 1
SO_C:       DS 1
SO_H:       DS 1
SO_L:       DS 2
SE_K:       DS 1

; ---------------------------------------------------------------- star cache (step 5a); STAR_TABLE itself is in ENG_A_PAGE
CACHE_STEP  EQU 18                      ; rebuild when the precession shift moves this many units (0.1 deg)
CACHE_OK:   DB 0                        ; 0 = cache never built
CACHE_PS:   DW 0                        ; PREC_SHIFT at the last build
CB_SRC:     DS 2
CB_DST:     DS 2
CB_N:       DS 2
STC_PTR:    DS 2
STC_K:      DS 1
STC_PS0:    DS 2
STAR_CACHE: DS STAR_COUNT*6             ; X, Y, Z (signed Q15) per star, same order as STAR_TABLE

CAL_STATE: DS ENGINE_STATE_SIZE            ; calendar and clock state block (see engine_state.asm)
CAL_DAYNO: DB $FF,$FF,$FF,$FF                ; day number of the date last computed by SHOW_DATE ($FFFFFFFF = none yet)
RW_END:                                 ; end of the variables and cache; the stack grows down from stack_top towards it

        DISPLAY "Engine code end (must be below $8000): ", /A, ENGINE_END
        DISPLAY "Engine code bytes free in slot 3: ", /D, $8000-ENGINE_END
        ASSERT ENGINE_END <= $8000, "Engine code overlaps the terrain code at $8000"
        DISPLAY "Variables end: ", /A, RW_END
        DISPLAY "Stack space bytes: ", /D, stack_top-RW_END
        DISPLAY "Stack space with SP at $FFFE: ", /D, $FFFE-RW_END
