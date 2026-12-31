; Data moved out of development.asm to fill alignment padding (patch_pad). If this and what is
; before it outgrow the gap, the aligned block moves up a whole page: check the padding DISPLAY.

Development_Text_Height:
        DEFB    "Height ",0
Development_Text_Metres:
        DEFB    " m",0
Development_Text_Place:
        DEFB    "Jump ",0
        IF DEBUG_TEXT
Development_Text_Tile:
        DEFB    "Grid ",0
Development_Text_Back:
        DEFB    "Back ",0
Development_Text_None:
        DEFB    "--",0
Development_Text_Light:
        DEFB    "Light ",0
Development_Text_Phases:
        DEFB    "Dawn ",0
        DEFB    "Day  ",0
        DEFB    "Dusk ",0
        DEFB    "Night",0
        ENDIF

Dim_Rows:       DEFB    0,1,2,3,4,5,6,7         ; clear
                DEFB    0,1,2,2,3,4,5,6         ; overcast
                DEFB    0,1,1,2,3,3,4,5         ; drizzle
                DEFB    0,0,1,2,2,3,3,4         ; storm

