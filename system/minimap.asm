; minimap.asm: 64 x 64 map in the top right corner, made of hardware sprites.
; Lives in page 44 (slot 1): call Minimap_Update only with that page mapped.
; Sprites 0..15 = the map (patterns 0..15), 16 = position dot, 17 = heading dot.
; North up. One pixel = 3 samples (150 m); the map covers samples 4..193 of the square.

Minimap_Update:                                 ; redraw only when the square has moved
        LD      HL,(Terrain_Sx0)
        LD      DE,(Minimap_Sx0)
        OR      A
        SBC     HL,DE
        JR      NZ,.draw
        LD      HL,(Terrain_Sy0)
        LD      DE,(Minimap_Sy0)
        OR      A
        SBC     HL,DE
        JP      Z,Minimap_Marker
.draw:  CALL    Minimap_Draw
        JP      Minimap_Marker

Minimap_Draw:
        LD      HL,(Terrain_Sx0)
        LD      (Minimap_Sx0),HL
        LD      HL,(Terrain_Sy0)
        LD      (Minimap_Sy0),HL
        CALL    Terrain_BeginSampling
        XOR     A
        LD      (Minimap_Sprite),A

.sprite:
        LD      BC,$303B
        OUT     (C),A                           ; selects the sprite and its pattern
        AND     3
        LD      D,A
        LD      E,48                            ; 16 pixels x 3 samples
        MUL     D,E
        LD      A,E
        ADD     A,4
        LD      (Minimap_X0),A                  ; west sample of this sprite
        LD      A,(Minimap_Sprite)
        SRL     A
        SRL     A
        LD      D,A
        LD      E,48
        MUL     D,E
        LD      A,193
        SUB     E
        LD      (Minimap_Y),A                   ; north sample of this sprite
        LD      A,16
        LD      (Minimap_Rows),A
.row:
        LD      A,(Minimap_X0)
        LD      (Minimap_X),A
        LD      A,16
        LD      (Minimap_Cols),A
.col:
        LD      A,(Minimap_X)
        LD      B,A
        LD      A,(Minimap_Y)
        LD      C,A
        CALL    Terrain_GetWord                 ; HL = height, class in bits 14..15
        LD      A,H
        AND     $C0
        JR      Z,.land
        CP      $C0
        LD      A,$13                           ; lake or river (LD keeps the flags)
        JR      NZ,.put
        LD      A,$0A                           ; sea
        JR      .put
.land:  LD      A,H
        AND     $3F                             ; height / 256 dm
        LD      HL,Minimap_Heights
        ADD     HL,A
        LD      A,(HL)
.put:   LD      BC,$005B
        OUT     (C),A
        LD      A,(Minimap_X)
        ADD     A,3
        LD      (Minimap_X),A
        LD      HL,Minimap_Cols
        DEC     (HL)
        JR      NZ,.col
        LD      A,(Minimap_Y)
        SUB     3
        LD      (Minimap_Y),A
        LD      HL,Minimap_Rows
        DEC     (HL)
        JR      NZ,.row

        ; attributes: x = 256 + (n and 3) * 16, y = (n / 4) * 16
        LD      BC,$0057
        LD      A,(Minimap_Sprite)
        AND     3
        SWAPNIB
        OUT     (C),A
        LD      A,(Minimap_Sprite)
        AND     $0C
        ADD     A,A
        ADD     A,A
        OUT     (C),A
        LD      A,1                             ; x bit 8
        OUT     (C),A
        LD      A,(Minimap_Sprite)
        OR      $80                             ; visible, pattern n
        OUT     (C),A

        LD      A,(Minimap_Sprite)
        INC     A
        LD      (Minimap_Sprite),A
        CP      16
        JP      NZ,.sprite
        CALL    Terrain_EndSampling

        LD      A,16
        LD      D,$E0                           ; red: position
        CALL    Minimap_Dot
        LD      A,17
        LD      D,$FF                           ; white: heading
        CALL    Minimap_Dot

        NEXTREG $4B,$E3                         ; sprite transparent colour
        LD      BC,$243B
        LD      A,$15
        OUT     (C),A
        INC     B
        IN      A,(C)
        OR      %00000011                       ; sprites on, also in the border area
        NEXTREG $15,A
        RET

; A = pattern, D = colour: a 3 x 3 dot in the top left corner
Minimap_Dot:
        LD      BC,$303B
        OUT     (C),A
        LD      BC,$005B
        LD      E,0
.next:  LD      A,E
        CP      $30
        JR      NC,.clear
        AND     $0F
        CP      3
        JR      NC,.clear
        OUT     (C),D
        JR      .step
.clear: LD      A,$E3
        OUT     (C),A
.step:  INC     E
        JR      NZ,.next
        RET

Minimap_Marker:
        LD      A,(Renderer3D_Camera_X)
        CALL    Minimap_ToPixel
        LD      (Minimap_MX),A
        LD      A,(Renderer3D_Camera_Y)
        CALL    Minimap_ToPixel
        LD      E,A
        LD      A,63
        SUB     E
        LD      (Minimap_MY),A

        ; position dot: its centre is pixel (1, 1) of the sprite
        LD      A,16
        LD      BC,$303B
        OUT     (C),A
        LD      HL,255                          ; 256 - 1
        LD      A,(Minimap_MX)
        ADD     HL,A
        LD      A,(Minimap_MY)
        DEC     A
        LD      E,16
        CALL    Minimap_Place

        ; heading dot, 5 pixels away
        LD      A,17
        LD      BC,$303B
        OUT     (C),A
        LD      A,(Renderer3D_Camera_Angle)
        ADD     A,8
        SWAPNIB
        AND     15                              ; 16 directions
        ADD     A,A
        LD      HL,Minimap_Nose
        ADD     HL,A
        LD      C,(HL)                          ; dx
        INC     HL
        LD      B,(HL)                          ; dy
        LD      A,C
        LD      E,A
        RLCA
        SBC     A,A
        LD      D,A                             ; DE = dx, signed
        LD      HL,255
        ADD     HL,DE
        LD      A,(Minimap_MX)
        ADD     HL,A
        LD      A,(Minimap_MY)
        DEC     A
        ADD     A,B
        LD      E,17
        ; fall through

; HL = x, A = y, E = pattern: the attributes of the selected sprite
Minimap_Place:
        LD      BC,$0057
        OUT     (C),L
        OUT     (C),A
        LD      A,H
        AND     1
        OUT     (C),A
        LD      A,E
        OR      $80
        OUT     (C),A
        RET

; A = sample 0..199 -> A = map pixel (sample - 4) / 3, not below 0
Minimap_ToPixel:
        SUB     4
        JR      NC,.ok
        XOR     A
.ok:    LD      D,A
        LD      E,171
        MUL     D,E
        LD      A,D
        SRL     A                               ; * 171 / 512 = / 3
        RET

; land colour by height / 25.6 m (RRRGGGBB)
Minimap_Heights:
        DEFS    2,$2C                           ; to 51 m
        DEFS    4,$50                           ; to 154 m
        DEFS    6,$74                           ; to 307 m
        DEFS    8,$90                           ; to 512 m
        DEFS    8,$8C                           ; to 717 m
        DEFS    8,$AD                           ; to 922 m
        DEFS    8,$92                           ; to 1126 m
        DEFS    20,$FF                          ; above

; heading dot offsets (dx, dy), from north, clockwise
Minimap_Nose:
        DEFB    0,-5, 2,-5, 4,-4, 5,-2, 5,0, 5,2, 4,4, 2,5
        DEFB    0,5, -2,5, -4,4, -5,2, -5,0, -5,-2, -4,-4, -2,-5

Minimap_Sx0:    DEFW    $FFFF
Minimap_Sy0:    DEFW    $FFFF
Minimap_Sprite: DEFB    0
Minimap_X0:     DEFB    0
Minimap_X:      DEFB    0
Minimap_Y:      DEFB    0
Minimap_Rows:   DEFB    0
Minimap_Cols:   DEFB    0
Minimap_MX:     DEFB    0
Minimap_MY:     DEFB    0
