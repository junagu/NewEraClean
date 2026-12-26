; ============================================================
; ZX Spectrum Next - 8x8 font module
; File: fonts.asm
; Assembler: SjASMPlus
;
; Draws 8x8 text into the Layer 2 back buffer through
; Renderer3D_PlotPixel and Renderer3D_UnmapLayer2
; (renderer_wireframe.asm). Call it after the terrain is drawn and
; before Renderer_Flip. It does not use the MMU manager or slot 5.
;
; Fonts: 96 glyphs, ASCII 32..127, 8 bytes per glyph, the top row
; first, the leftmost pixel in bit 7.
;   ID 0 = DockingBay      (font_dockingbay.asm)
;   ID 1 = ZX Space Highway (font_spacehighway.asm)
; Each table is 768 bytes, so only the fonts switched on below are
; assembled. The glyph tables are NOT included from this file:
; development.asm includes this file and then each enabled table
; (after fonts.asm, so these switches are already defined).
;
; Public API (A = 0 success, A = 1 error):
;   Font_Select        A = font ID
;   Font_SetPosition   HL = X (0..319), C = Y (top left of the next glyph)
;   Font_SetColour     A = Layer 2 palette index
;   Font_PrintChar     A = ASCII 32..127; draws a glyph, X += 8
;   Font_PrintString   HL = zero-terminated text
;   Font_PrintNumber   HL = unsigned number, decimal, no leading zeros
;   Font_PrintTenths   HL = value in tenths, printed as "n.t"
;
; Clipping: rows below Y = 255 are not drawn. A glyph that would not
; fit before the right edge (X above 312, or X negative as a 16-bit
; number) is dropped, and X then stays at 320 for the rest of that
; line. Characters outside
; 32..127 are rejected by Font_PrintChar and skipped by
; Font_PrintString. Every routine clobbers all registers.
;
; Interrupts: PlotPixel disables them when it maps Layer 2, and
; Font_PrintChar ends with Renderer3D_UnmapLayer2, which enables
; them again.
; ============================================================

FONT_USE_DOCKINGBAY     EQU 1           ; assemble font ID 0
FONT_USE_SPACEHIGHWAY   EQU 0           ; assemble font ID 1

        ASSERT FONT_USE_DOCKINGBAY || FONT_USE_SPACEHIGHWAY, "Enable at least one font"

FONT_ASCII_FIRST        EQU 32
FONT_ASCII_COUNT        EQU 96
FONT_X_LIMIT            EQU 312         ; last X at which a glyph still fits (320 wide)

; ============================================================
; Font_Select
; Input:  A = font ID (0 DockingBay, 1 Space Highway)
; Output: A = 0 success, A = 1 unknown or not assembled font
; ============================================================

Font_Select:

        IF FONT_USE_DOCKINGBAY
        OR      A
        LD      HL,Font_DockingBay_Data
        JR      Z,Font_Select_Set
        ENDIF

        IF FONT_USE_SPACEHIGHWAY
        CP      1
        LD      HL,Font_SpaceHighway_Data
        JR      Z,Font_Select_Set
        ENDIF

        LD      A,1
        RET

Font_Select_Set:

        LD      (Font_Selected_Table),HL
        XOR     A
        RET


; ============================================================
; Font_SetPosition
; Input:  HL = X pixel (0..319), C = Y pixel (top left of the next glyph)
; Preserves HL. Clobbers A.
; ============================================================

Font_SetPosition:

        LD      (Font_X),HL
        LD      A,C
        LD      (Font_Y),A
        RET


; ============================================================
; Font_SetColour
; Input:  A = Layer 2 palette index
; ============================================================

Font_SetColour:

        LD      (Font_Colour),A
        RET


; ============================================================
; Font_PrintChar
;
; Input:  A = ASCII character (32..127)
; Output: A = 0 drawn (X advances by 8)
;         A = 1 not drawn: invalid character, or no room at the
;               right edge
; ============================================================

Font_PrintChar:

        CP      FONT_ASCII_FIRST
        JR      C,Font_PrintChar_Error
        CP      FONT_ASCII_FIRST + FONT_ASCII_COUNT
        JR      NC,Font_PrintChar_Error

        ; No room for a whole glyph at the right edge (or X negative): drop it.
        LD      B,A
        LD      HL,(Font_X)
        LD      DE,FONT_X_LIMIT + 1
        OR      A
        SBC     HL,DE
        JR      NC,Font_PrintChar_Error
        ; Lines below the compass go to the tilemap (tilemap.asm), not into Layer 2.
        LD      A,(Font_Y)
        CP      TEXT_TILE_Y
        LD      A,B
        JR      C,Font_PrintChar_Glyph
        CALL    Tilemap_PutChar
        JP      Font_PrintChar_Advance

Font_PrintChar_Glyph:

        ; Glyph address = table + (ASCII - 32) * 8 (16-bit: up to 760).
        SUB     FONT_ASCII_FIRST
        LD      L,A
        LD      H,0
        ADD     HL,HL
        ADD     HL,HL
        ADD     HL,HL
        LD      DE,(Font_Selected_Table)
        ADD     HL,DE
        LD      (Font_GlyphPtr),HL

        LD      A,(Font_Y)
        LD      (Font_RowY),A
        LD      A,8
        LD      (Font_Row),A

Font_PrintChar_Row:

        LD      A,(Font_RowY)
        LD      C,A                             ; C = screen Y

        LD      HL,(Font_GlyphPtr)
        LD      E,(HL)                          ; E = row bits, leftmost in bit 7
        INC     HL
        LD      (Font_GlyphPtr),HL

        LD      HL,(Font_X)                     ; HL = screen X
        LD      A,(Font_Colour)
        LD      D,A                             ; D = colour

        ; Shift the row left one pixel at a time; a 1 shifted out is a
        ; pixel. Stops early when no 1 bits are left. PlotPixel
        ; preserves BC, DE and HL.
Font_PrintChar_Pixel:

        SLA     E
        JR      NC,Font_PrintChar_Blank
        CALL    Renderer3D_PlotPixel

Font_PrintChar_Blank:

        INC     HL
        LD      A,E
        OR      A
        JR      NZ,Font_PrintChar_Pixel

        LD      HL,Font_RowY
        INC     (HL)
        JR      Z,Font_PrintChar_Done           ; Y wrapped past 255: no more rows
        LD      HL,Font_Row
        DEC     (HL)
        JR      NZ,Font_PrintChar_Row

Font_PrintChar_Done:

        CALL    Renderer3D_UnmapLayer2

Font_PrintChar_Advance:

        ; X += 8 (at most 320, where nothing more fits on this line).
        LD      HL,(Font_X)
        LD      DE,8
        ADD     HL,DE
        LD      (Font_X),HL
        XOR     A
        RET

Font_PrintChar_Error:

        LD      A,1
        RET


; ============================================================
; Font_PrintString
; Input:  HL = zero-terminated text
; Invalid characters are skipped; the string continues.
; ============================================================

Font_PrintString:

        LD      (Font_StringPtr),HL

Font_PrintString_Next:

        LD      HL,(Font_StringPtr)
        LD      A,(HL)
        OR      A
        RET     Z
        INC     HL
        LD      (Font_StringPtr),HL
        CALL    Font_PrintChar
        JR      Font_PrintString_Next


; ============================================================
; Font_PrintNumber
; Input:  HL = unsigned number (0..65535)
; Prints it in decimal without leading zeros (0 prints "0").
; ============================================================

Font_PrintNumber:

        LD      (Font_Number),HL
        LD      HL,Font_Powers
        LD      (Font_PowerPtr),HL
        XOR     A
        LD      (Font_NumStarted),A

Font_PrintNumber_Digit:

        LD      HL,(Font_PowerPtr)
        LD      E,(HL)
        INC     HL
        LD      D,(HL)                          ; DE = power of ten
        INC     HL
        LD      (Font_PowerPtr),HL

        ; C = number of times DE goes into the number; the number keeps the rest.
        LD      HL,(Font_Number)
        LD      C,0

Font_PrintNumber_Sub:

        OR      A
        SBC     HL,DE
        JR      C,Font_PrintNumber_Over
        INC     C
        JR      Font_PrintNumber_Sub

Font_PrintNumber_Over:

        ADD     HL,DE
        LD      (Font_Number),HL

        ; Skip a leading zero, but always print the last digit.
        LD      A,C
        OR      A
        JR      NZ,Font_PrintNumber_Print
        LD      A,(Font_NumStarted)
        OR      A
        JR      NZ,Font_PrintNumber_Print
        LD      A,E
        DEC     A
        OR      D                               ; zero when the power is 1
        JR      NZ,Font_PrintNumber_Next

Font_PrintNumber_Print:

        LD      A,1
        LD      (Font_NumStarted),A
        LD      A,C
        ADD     A,'0'
        CALL    Font_PrintChar

Font_PrintNumber_Next:

        LD      HL,(Font_PowerPtr)
        LD      DE,Font_PowersEnd
        OR      A
        SBC     HL,DE
        JR      NZ,Font_PrintNumber_Digit
        RET


; ============================================================
; Font_PrintTenths
; Input:  HL = value in tenths (for example decimetres: 2839
;         prints "283.9")
; ============================================================

Font_PrintTenths:

        LD      DE,10
        LD      BC,0

Font_PrintTenths_Sub:

        OR      A
        SBC     HL,DE
        JR      C,Font_PrintTenths_Over
        INC     BC
        JR      Font_PrintTenths_Sub

Font_PrintTenths_Over:

        ADD     HL,DE                           ; HL = remainder 0..9
        LD      A,L
        LD      (Font_Tenth),A
        LD      H,B
        LD      L,C                             ; HL = whole part
        CALL    Font_PrintNumber

        LD      A,'.'
        CALL    Font_PrintChar

        LD      A,(Font_Tenth)
        ADD     A,'0'
        JP      Font_PrintChar


Font_Powers:
        DW      10000,1000,100,10,1
Font_PowersEnd:


; ------------------------------------------------------------
; Private state
; ------------------------------------------------------------

Font_Selected_Table:
        IF FONT_USE_DOCKINGBAY
        DW      Font_DockingBay_Data
        ELSE
        DW      Font_SpaceHighway_Data
        ENDIF

Font_GlyphPtr:          DW      0
Font_StringPtr:         DW      0
Font_Number:            DW      0
Font_PowerPtr:          DW      0
Font_X:                 DEFW    0
Font_Y:                 DEFB    0
Font_Colour:            DEFB    $FF             ; white in the default palette
Font_RowY:              DEFB    0
Font_Row:               DEFB    0
Font_NumStarted:        DEFB    0
Font_Tenth:             DEFB    0
