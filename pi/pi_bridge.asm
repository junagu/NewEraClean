; ============================================================================
; pi_bridge.asm  -  the Raspberry Pi bridge, code for the bridge page (PI_PAGE_A)
;
; Assembled into page PI_PAGE_A at $2000 (slot 1).  It is only visible while pi_glue.asm's PI_Far has
; mapped it there, so it must not call anything that maps Layer 2 into slots 0/1 (the font and
; renderer drawing routines) and it must not be left with interrupts of its own.  It may read and
; write main memory freely.  Entry points (called through PI_Far, HL = address):
;
;   PIP_Init       start the service on the Pi, wait for its build of terrain.c, switch to PI_RATE_IDX.
;                  Needs the service text page (PI_PAGE_B) mapped at slot 0.  Carry = failed.
;   PIP_PushBlock  send the block Terrain_LoadBlock has just read: the page is mapped at TERRAIN_WINDOW,
;                  the block is (Terrain_BlkX, Terrain_BlkY).  Carry = failed.
;   PIP_PushSea    the block (Terrain_BlkX, Terrain_BlkY) is all sea: 4 bytes on the wire.
;   PIP_Sync       take the reply of the last push.  Carry = failed.
;   PIP_Compare    stage 1 check: ask the Pi for the 26 fine rows of the frame just drawn and compare
;                  them with Renderer3D_Mesh_Points; the result is in PI_CmpState / PI_CmpBad / ...
;
; Every push leaves the reply of its last chunk outstanding (the next call collects it first), so the
; Z80 is not held up waiting for the Pi.
; ============================================================================

PI_RATE_IDX     EQU 0                   ; 0..5 = 115200 230400 460800 921600 1500000 3000000
PI_BUILD_POLLS  EQU 240                 ; how long Init waits for the Pi's gcc: polls of 25 frames (2 minutes)
PI_TRIES        EQU 3                   ; start attempts
PI_ACK_FRAMES   EQU 25                  ; how long a reply may take before the Pi is given up (0.5 s)

PIB_T_STATS     EQU 4
PIB_T_PUT       EQU 18
PIB_T_SEA       EQU 19
PIB_T_P1        EQU 20
PIP_FINE_BYTES  EQU 26 * 21 * 2         ; the fine rows: 26 rows x 21 points x (Y, shade)

; ---------------------------------------------------------------------------
; Border while it runs (a hang leaves the colour of its stage; PI_Stage keeps the number):
;   red = entering   cyan = UART set-up   yellow = shell set-up   white = sending the service, waiting for hello
;   black/blue flashing = waiting for the Pi's gcc   black = switching the baud rate
PIP_Init:
        ld      a,2
        ld      (PI_Stage),a
        ld      a,5
        out     ($FE),a
        call    PIL_Init
        ld      a,PI_TRIES
        ld      (PIP_Tries),a
.try:   call    PIP_Quit                ; an old service would swallow the upload
        ld      a,3
        ld      (PI_Stage),a
        ld      a,6
        out     ($FE),a
        call    PIL_ShellSetup
        jr      c,.again
        ld      a,4
        ld      (PI_Stage),a
        ld      a,7
        out     ($FE),a
        call    PIB_Start
        jr      nc,.up
.again: ld      hl,PIP_Tries
        dec     (hl)
        jr      nz,.try
        xor     a
        out     ($FE),a
        scf
        ret
.up:    ld      a,5
        ld      (PI_Stage),a
        ld      a,PI_BUILD_POLLS
        ld      (PIP_Polls),a
.poll:  ld      a,PIB_T_STATS
        ld      hl,0
        ld      bc,0
        call    PIB_Call
        ret     c
        ld      a,(PIB_RBuf+2)          ; 0 gcc running, 1 built, 2 no C, 3 from the cache
        or      a
        jr      nz,.built
        ld      a,(PIP_Polls)           ; border stripes (black / blue) while the Pi works
        and     1
        out     ($FE),a
        ld      b,25
.w:     halt
        djnz    .w
        ld      hl,PIP_Polls
        dec     (hl)
        jr      nz,.poll
        xor     a
        out     ($FE),a
        scf                             ; it never finished
        ret
.built: push    af
        xor     a
        out     ($FE),a
        ld      a,6
        ld      (PI_Stage),a
        pop     af
        cp      2
        jr      nz,.rate
        scf                             ; the Pi cannot build the library
        ret
.rate:  ld      a,PI_RATE_IDX
        call    PIB_SetRate
        ret     c
        ld      hl,PI_ACK_FRAMES
        ld      (PIB_CollectFrames),hl
        xor     a
        ld      (PIP_PendF),a
        ld      a,7
        ld      (PI_Stage),a
        ret                             ; carry clear

; ---------------------------------------------------------------------------
; Stop a service left running.  A shell with no service gets junk, then ctrl-E ctrl-U (clear line), LF.
PIP_Quit:
        ld      hl,PIP_QuitBytes
        ld      b,10
.q:     ld      a,(hl)
        inc     hl
        push    hl
        push    bc
        call    PIL_Put
        pop     bc
        pop     hl
        djnz    .q
        ld      hl,PIL_SETTLE_FRAMES
        jp      PIL_Quiet

PIP_QuitBytes:  DB $A5,$02,$00,$00,$00,$02,$08,$05,$15,$0A
PIP_Tries:      DB 0

; ---------------------------------------------------------------------------
PIP_Sync:                               ; take the reply that is still to come, if any.  Carry = failed
        ld      a,(PIP_PendF)
        or      a
        ret     z
        xor     a
        ld      (PIP_PendF),a
        ld      a,(PIP_Pend)
        jp      PIB_Collect

; ---------------------------------------------------------------------------
PIP_PushBlock:
        call    PIP_Sync
        ret     c
        ld      hl,(Terrain_BlkX)
        ld      (PIP_Hdr),hl
        ld      hl,(Terrain_BlkY)
        ld      (PIP_Hdr+2),hl
        ld      hl,0
        ld      (PIP_Hdr+4),hl          ; byte offset of the chunk in the block
        ld      hl,TERRAIN_WINDOW
        ld      (PIP_Ptr),hl
        ld      a,4
        ld      (PIP_N),a
.chunk: ld      a,PIB_T_PUT
        ld      hl,(PIP_Ptr)
        ld      bc,2048
        ld      de,PIP_Hdr
        call    PIB_PostH
        ret     c
        ld      a,(PIP_PendF)           ; the reply of the chunk before this one
        or      a
        jr      z,.nopend
        ld      a,(PIP_Pend)
        call    PIB_Collect
        ret     c
.nopend:
        ld      a,(PIB_Seq)
        ld      (PIP_Pend),a            ; this chunk's reply is taken after the next one is sent
        ld      a,1
        ld      (PIP_PendF),a
        ld      hl,(PIP_Ptr)
        ld      de,2048
        add     hl,de
        ld      (PIP_Ptr),hl
        ld      hl,(PIP_Hdr+4)
        add     hl,de
        ld      (PIP_Hdr+4),hl
        ld      hl,PIP_N
        dec     (hl)
        jr      nz,.chunk
        or      a
        ret                             ; the last chunk's reply stays outstanding (PIP_Sync)

; ---------------------------------------------------------------------------
PIP_PushSea:
        call    PIP_Sync
        ret     c
        ld      hl,(Terrain_BlkX)
        ld      (PIP_Hdr),hl
        ld      hl,(Terrain_BlkY)
        ld      (PIP_Hdr+2),hl
        ld      a,PIB_T_SEA
        ld      hl,PIP_Hdr
        ld      bc,4
        call    PIB_Post
        ret     c
        ld      a,(PIB_Seq)
        ld      (PIP_Pend),a
        ld      a,1
        ld      (PIP_PendF),a
        or      a
        ret

; ---------------------------------------------------------------------------
        IF PI_COMPARE
; PIP_Compare: the request is built from the renderer's own variables, which still hold what
; Renderer3D_DrawMesh used for the frame just drawn.  PI_CmpState: 1 = same, 2 = differs, 3 = no answer.
PIP_Compare:
        call    PIP_Sync
        jp      c,.noans
        ld      hl,(Renderer3D_Camera_XFrac)
        ld      (PIP_Req),hl
        ld      hl,(Renderer3D_Camera_YFrac)
        ld      (PIP_Req+2),hl
        ld      a,(Renderer3D_Camera_Angle)
        ld      (PIP_Req+4),a
        ld      a,(Glue_LightWE)
        ld      (PIP_Req+5),a
        ld      hl,(Renderer3D_Camera_Height)
        ld      (PIP_Req+6),hl
        ld      hl,(Renderer3D_Horizon)
        ld      (PIP_Req+8),hl
        ld      hl,(Terrain_Sx0)
        ld      (PIP_Req+10),hl
        ld      hl,(Terrain_Sy0)
        ld      (PIP_Req+12),hl
        ld      a,(Glue_LightWN)
        ld      (PIP_Req+14),a
        xor     a
        ld      (PIP_Req+15),a
        call    PIL_Drain               ; nothing is outstanding now
        ld      a,PIB_T_P1
        ld      hl,PIP_Req
        ld      bc,16
        call    PIB_Post
        jp      c,.noans
        ld      a,(PIB_Seq)
        call    PIB_Collect
        jp      c,.noans
        ld      hl,(PIB_RLen)
        ld      de,PIP_FINE_BYTES
        or      a
        sbc     hl,de
        jp      nz,.noans
        ld      hl,0
        ld      (PI_CmpBad),hl
        ld      hl,Renderer3D_Mesh_Points
        ld      de,PIB_RBuf
        ld      bc,PIP_FINE_BYTES
.cmp:   ld      a,(de)
        cp      (hl)
        call    nz,.bad
        inc     hl
        inc     de
        dec     bc
        ld      a,b
        or      c
        jr      nz,.cmp
        ld      hl,(PI_CmpBad)
        ld      a,h
        or      l
        ld      a,1
        jr      z,.store
        inc     a
.store: ld      (PI_CmpState),a
        ret
.noans: ld      a,3
        ld      (PI_CmpState),a
        scf
        ret
; a byte differs: A = the Pi's byte, (HL) = the Z80's, BC = bytes left including this one.  Counts it and,
; for the first one, keeps its position and both values.  Keeps HL, DE and BC.
.bad:   push    hl
        push    de
        push    bc
        ld      c,a                     ; C = the Pi's byte
        ld      a,(hl)
        ld      b,a                     ; B = the Z80's byte
        ld      hl,(PI_CmpBad)
        ld      a,h
        or      l
        jr      nz,.more
        ld      a,b
        ld      (PI_CmpZ80),a
        ld      a,c
        ld      (PI_CmpPi),a
        pop     bc                      ; the counter again, for the position
        push    bc
        ld      hl,PIP_FINE_BYTES
        or      a
        sbc     hl,bc
        ld      (PI_CmpFirst),hl
        ld      hl,(PI_CmpBad)
.more:  inc     hl
        ld      (PI_CmpBad),hl
        pop     bc
        pop     de
        pop     hl
        ret

; ---------------------------------------------------------------------------
        ENDIF
; PIP_Rows (stage 2): the request of PIP_Compare, answered with the 26 fine rows, which are copied into
; Renderer3D_Mesh_Points (rows 0..25).  Carry set = no usable answer: the caller keeps the Z80's rows.
; Called by Pi_Rows from the start of Renderer3D_DrawMesh, where the camera variables are the ones pass 1 uses.
PIP_Rows:
        call    PIP_Sync
        ret     c
        ld      hl,(Renderer3D_Camera_XFrac)
        ld      (PIP_Req),hl
        ld      hl,(Renderer3D_Camera_YFrac)
        ld      (PIP_Req+2),hl
        ld      a,(Renderer3D_Camera_Angle)
        ld      (PIP_Req+4),a
        ld      a,(Glue_LightWE)
        ld      (PIP_Req+5),a
        ld      hl,(Renderer3D_Camera_Height)
        ld      (PIP_Req+6),hl
        ld      hl,(Renderer3D_Horizon)
        ld      (PIP_Req+8),hl
        ld      hl,(Terrain_Sx0)
        ld      (PIP_Req+10),hl
        ld      hl,(Terrain_Sy0)
        ld      (PIP_Req+12),hl
        ld      a,(Glue_LightWN)
        ld      (PIP_Req+14),a
        xor     a
        ld      (PIP_Req+15),a
        call    PIL_Drain               ; nothing is outstanding now
        ld      a,PIB_T_P1
        ld      hl,PIP_Req
        ld      bc,16
        call    PIB_Post
        ret     c
        ld      a,(PIB_Seq)
        call    PIB_Collect
        ret     c
        ld      hl,(PIB_RLen)
        ld      de,PIP_FINE_BYTES
        or      a
        sbc     hl,de
        jr      nz,.bad
        ld      hl,PIB_RBuf
        ld      de,Renderer3D_Mesh_Points
        ld      bc,PIP_FINE_BYTES
        ldir
        or      a                       ; carry clear
        ret
.bad:   scf
        ret

; ---------------------------------------------------------------------------
PIP_Polls:      DEFB 0
PIP_PendF:      DEFB 0                  ; 1 = a reply is still to be taken
PIP_Pend:       DEFB 0                  ; its sequence number
PIP_N:          DEFB 0
PIP_Ptr:        DEFW 0
PIP_Hdr:        DEFS 6,0                ; bx, by, byte offset
PIP_Req:        DEFS 16,0               ; the TERRAIN_P1 request

; ---------------------------------------------------------------------------
; The link library (code, tables, variables, the reply buffer).  Its service text goes to PI_PAGE_B.
        INCLUDE "pi/pilink.asm"
PIP_PageEnd EQU PIB_PageEnd
