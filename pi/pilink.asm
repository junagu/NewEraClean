; ============================================================================
; pilink.asm  v0.8  -  the whole PiLink module in ONE include
;
;   PART 1  text layer    (PIL_*, v0.7)  shell commands over the Pi UART
;   PART 2  binary layer  (PIB_*, v0.1)  framed requests/replies to the service on the Pi
;                          the service text (svc.py) and the baud tables sit between
;                          @@SVC-BEGIN@@ / @@RATES-BEGIN@@ markers: python3 build.py
;                          rewrites those blocks in place, so this file is always complete.
;
; The including program defines PIL_FRAMES (address of a frame counter WORD) and
; includes this file once.  Everything else is in here.
; ============================================================================

; ============================================================================
; pilink.asm  v0.7  -  Spectrum Next <-> Raspberry Pi UART, text-command layer
; Assembler: SjASMPlus (--zxnext).  Include it from your program.
;
; WHAT CHANGED FROM v0.5 (uart_test.asm)
;   - Every wait is bounded and measured in FRAMES (20 ms), not poll counts,
;     so the timeouts mean the same at 3.5 and 28 MHz.  Nothing can hang.
;   - Draining the receive FIFO no longer waits for a timeout (it just empties
;     what is already there); the old code paid about 3 timeouts per call.
;   - A reply ends at LF, or at a short silent gap (printf prints no LF).
;   - Frame timings of every call are recorded (PIL_TFirst, PIL_ExecT).
;   - Echo is switched off once (PIL_ShellSetup), not twice per call.
;   - nextpi-exec replies are framed  FF FF <text> FE  (seen on the real Pi), so
;     the reply starts at FF FF and ends at FE: no guessing from silence, and
;     stale prompts before FF FF are ignored.  An empty reply is valid.
;   - PIL_ExecRaw (unframed shell lines) uses an "echo @;" marker instead.
;
; THE INCLUDING PROGRAM MUST DEFINE
;   PIL_FRAMES   address of a WORD that counts frames (50 per second) and is
;                incremented by an interrupt.  Standalone test: Irq_Frames.
;                In the terrain project: Irq_Frames in runtime.asm.
;
; PUBLIC ROUTINES (carry set = failure/timeout unless stated)
;   PIL_Init          Route the Next UART to the Pi.  Clobbers AF,BC.
;   PIL_Put           A = byte.  A kept on return.  Clobbers BC,DE,HL.
;   PIL_Poll          Non-blocking: A = byte (carry clear) or carry set.
;   PIL_Get           HL = frames to wait.  A = byte.  Clobbers BC,DE,HL.
;   PIL_Drain         Discard whatever is already waiting.  Clobbers AF,BC.
;   PIL_Quiet         HL = idle frames: discard bytes until the line has been
;                     silent that long.  Carry set if it never went quiet.
;   PIL_SendStr       HL = zero-terminated string.
;   PIL_ShellSetup    "stty -echo", then wait for the shell to go quiet.
;   PIL_ShellRestore  "stty echo".
;   PIL_Exec          HL = command text (no prefix, no newline).  Sent as
;                     "nextpi-exec <command>".  Reply in PIL_RxBuf
;                     (zero-terminated, first line, up to 63 characters).
;   PIL_ExecRaw       The same without the "nextpi-exec " prefix.
;
; RESULTS (words/bytes in memory)
;   PIL_RxBuf, PIL_RxLen   the reply text and its length
;   PIL_TFirst   frames from the start of the call to the first reply byte
;                (includes PIL_QUIET_FRAMES of start-up quiet)
;   PIL_ExecT    frames for the whole call
;
; NOT VERIFIED: the status bits (bit 0 = data waiting, bit 4 = transmitter
; ready) are the ones the working v0.5 test used.  No baud rate is set here.
; ============================================================================

UART_TX_STATUS  EQU $133B       ; read status, write a byte to send
UART_RX_DATA    EQU $143B       ; read a received byte
UART_SELECT     EQU $153B       ; bit 6: 0 = ESP, 1 = Pi
NEXTREG_SELECT  EQU $243B
NEXTREG_DATA    EQU $253B

PIL_TX_READY_BIT   EQU 4        ; status bit: transmitter ready (as v0.5)

; ---- tuning (frames are 20 ms).  First guesses: the test measures the truth.
PIL_TX_FRAMES      EQU 5        ; give up sending one byte after this
PIL_QUIET_FRAMES   EQU 2        ; silence needed before each command
PIL_SETTLE_FRAMES  EQU 25       ; silence needed after stty -echo / echo
PIL_EXEC_FRAMES    EQU 250      ; wait this long for the first reply byte
PIL_IDLE_FRAMES    EQU 5        ; silence that ends a reply with no LF
PIL_RXMAX          EQU 63       ; longest reply kept (buffer is 64)

; ---------------------------------------------------------------------------
PIL_Init:
        ld      bc,NEXTREG_SELECT
        ld      a,$83                   ; enable UART port decoding
        out     (c),a
        inc     b
        in      a,(c)
        or      $10
        out     (c),a
        ld      bc,NEXTREG_SELECT
        ld      a,$A0                   ; Pi UART GPIO routing, keep other bits
        out     (c),a
        inc     b
        in      a,(c)
        or      $30
        out     (c),a
        ld      bc,UART_SELECT          ; select the Pi
        in      a,(c)
        or      $40
        out     (c),a
        ret

; ---------------------------------------------------------------------------
; Timer helpers.  Both keep BC and DE.
; PIL_SetDeadline: HL = frames to wait; stores the deadline.  Clobbers HL, AF.
; PIL_Expired: carry set when the deadline has been reached.  Clobbers HL, AF.
; Valid for waits under 32768 frames (the difference is tested by its sign).
PIL_SetDeadline:
        push    de
        ld      de,(PIL_FRAMES)
        add     hl,de
        ld      (PIL_Dead),hl
        pop     de
        ret

PIL_Expired:
        push    de
        ld      hl,(PIL_FRAMES)
        ld      de,(PIL_Dead)
        or      a
        sbc     hl,de                   ; frames - deadline
        pop     de
        bit     7,h                     ; negative = not there yet
        jr      nz,.not
        scf
        ret
.not:   or      a
        ret

; ---------------------------------------------------------------------------
PIL_Put:
        ld      d,a
        ld      bc,UART_TX_STATUS
        in      a,(c)
        bit     PIL_TX_READY_BIT,a
        jr      nz,.send                ; normal case: no timer needed
        ld      hl,PIL_TX_FRAMES
        call    PIL_SetDeadline
.wait:  in      a,(c)
        bit     PIL_TX_READY_BIT,a
        jr      nz,.send
        call    PIL_Expired
        jr      nc,.wait
        ld      a,d
        scf
        ret
.send:  ld      a,d
        out     (c),a
        or      a                       ; carry clear, A kept
        ret

; ---------------------------------------------------------------------------
PIL_Poll:
        ld      bc,UART_TX_STATUS
        in      a,(c)
        bit     0,a
        jr      z,.none
        ld      bc,UART_RX_DATA
        in      a,(c)
        or      a
        ret
.none:  scf
        ret

PIL_Get:
        call    PIL_Poll
        ret     nc
        call    PIL_SetDeadline
.wait:  call    PIL_Poll
        ret     nc
        call    PIL_Expired
        jr      nc,.wait
        scf
        ret

PIL_Drain:
        call    PIL_Poll
        jr      nc,PIL_Drain
        ret

; HL = idle frames.  Carry set if more than 2048 bytes keep arriving.
PIL_Quiet:
        ld      (PIL_QFrames),hl
        ld      hl,2048
        ld      (PIL_QLeft),hl
.again: ld      hl,(PIL_QFrames)
        call    PIL_SetDeadline
.poll:  call    PIL_Poll
        jr      c,.none
        ld      hl,(PIL_QLeft)          ; a byte arrived: restart the timer
        dec     hl
        ld      (PIL_QLeft),hl
        ld      a,h
        or      l
        jr      nz,.again
        scf                             ; it never stops talking
        ret
.none:  call    PIL_Expired
        jr      nc,.poll
        or      a
        ret

; ---------------------------------------------------------------------------
PIL_SendStr:
        ld      a,(hl)
        or      a
        ret     z                       ; end of string, carry clear
        push    hl
        call    PIL_Put
        pop     hl
        ret     c
        inc     hl
        jr      PIL_SendStr

PIL_ShellSetup:
        ld      hl,PIL_StrEchoOff
        call    PIL_SendStr
        ret     c
        ld      hl,PIL_SETTLE_FRAMES
        jp      PIL_Quiet

PIL_ShellRestore:
        ld      hl,PIL_StrEchoOn
        call    PIL_SendStr
        ret     c
        ld      hl,PIL_SETTLE_FRAMES
        jp      PIL_Quiet

; ---------------------------------------------------------------------------
PIL_Exec:                               ; framed: "nextpi-exec <cmd>"
        ld      a,1
        jr      PIL_ExecGo
PIL_ExecRaw:                            ; unframed: line goes to the shell as is
        xor     a
PIL_ExecGo:
        ld      (PIL_UsePrefix),a
        ld      (PIL_CmdPtr),hl
        ld      hl,(PIL_FRAMES)
        ld      (PIL_T0),hl
        ld      hl,0
        ld      (PIL_TFirst),hl
        ld      (PIL_ExecT),hl
        xor     a
        ld      (PIL_RxLen),a
        ld      (PIL_RxBuf),a
        ld      (PIL_LineEnd),a
        ld      hl,PIL_QUIET_FRAMES
        call    PIL_Quiet
        jp      c,.fail
        ld      a,(PIL_UsePrefix)
        or      a
        jr      z,.rawmark
        ld      hl,PIL_Prefix
        call    PIL_SendStr
        jp      c,.fail
        jr      .cmd
.rawmark:
        ld      hl,PIL_StrMark          ; raw replies carry no frame: use a marker
        call    PIL_SendStr
        jp      c,.fail
.cmd:   ld      hl,(PIL_CmdPtr)
        call    PIL_SendStr
        jp      c,.fail
        ld      a,10
        call    PIL_Put
        jp      c,.fail
        ld      a,(PIL_UsePrefix)
        or      a
        jp      nz,.fsync

; ---- raw reply: skip to the "@" marker line, then take the first line
.sync:  ld      hl,PIL_EXEC_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      '@'
        jr      nz,.sync
        ld      hl,PIL_EXEC_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      13
        jr      z,.first
        cp      10
        jr      z,.first
        jr      .sync
.first: ld      hl,PIL_EXEC_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      10
        jr      z,.first
        cp      13
        jr      z,.first
        ld      c,a
        call    PIL_Elapsed
        ld      (PIL_TFirst),hl
        jr      .store
.next:  ld      hl,PIL_IDLE_FRAMES      ; LF or silence ends a raw reply
        call    PIL_Get
        jr      c,.done
        cp      10
        jr      z,.done
        cp      13
        jr      z,.next
        ld      c,a
.store: ld      a,(PIL_RxLen)
        ld      e,a
        ld      d,0
        ld      hl,PIL_RxBuf
        add     hl,de
        ld      (hl),c
        inc     a
        ld      (PIL_RxLen),a
        cp      PIL_RXMAX
        jr      c,.next
.done:  ld      a,(PIL_RxLen)
        or      a
        jp      z,.fail
        jp      .finish

; ---- framed reply:  FF FF <text> FE   (stale bytes before FF FF are skipped)
.fsync: ld      hl,PIL_EXEC_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      $FF
        jr      nz,.fsync
        ld      hl,PIL_IDLE_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      $FF
        jr      nz,.fsync
        call    PIL_Elapsed
        ld      (PIL_TFirst),hl
.fnext: ld      hl,PIL_EXEC_FRAMES
        call    PIL_Get
        jp      c,.fail
        cp      $FE
        jr      z,.finish               ; end of reply (may be empty)
        cp      13
        jr      z,.fnext
        cp      10
        jr      nz,.fchar
        ld      a,(PIL_RxLen)           ; LF after text: keep first line only
        or      a
        jr      z,.fnext
        ld      a,1
        ld      (PIL_LineEnd),a
        jr      .fnext
.fchar: ld      c,a
        ld      a,(PIL_LineEnd)
        or      a
        jr      nz,.fnext
        ld      a,(PIL_RxLen)
        cp      PIL_RXMAX
        jr      nc,.fnext               ; buffer full: swallow the rest up to FE
        ld      e,a
        ld      d,0
        ld      hl,PIL_RxBuf
        add     hl,de
        ld      (hl),c
        inc     a
        ld      (PIL_RxLen),a
        jr      .fnext

.finish:
        ld      a,(PIL_RxLen)
        ld      e,a
        ld      d,0
        ld      hl,PIL_RxBuf
        add     hl,de
        ld      (hl),0
        call    PIL_Elapsed
        ld      (PIL_ExecT),hl
        or      a                       ; carry clear = success
        ret
.fail:  call    PIL_Elapsed
        ld      (PIL_ExecT),hl
        scf
        ret

; HL = frames since the call began.  Clobbers DE, AF.
PIL_Elapsed:
        ld      hl,(PIL_FRAMES)
        ld      de,(PIL_T0)
        or      a
        sbc     hl,de
        ret

; ---------------------------------------------------------------------------
PIL_StrMark:   DB "echo @;",0
PIL_Prefix:     DB "nextpi-exec ",0
PIL_StrEchoOff: DB "stty -echo",10,0
PIL_StrEchoOn:  DB "stty echo",10,0

PIL_Dead:       DW 0
PIL_QFrames:    DW 0
PIL_QLeft:      DW 0
PIL_T0:         DW 0
PIL_TFirst:     DW 0
PIL_ExecT:      DW 0
PIL_CmdPtr:     DW 0
PIL_UsePrefix:  DB 0
PIL_LineEnd:    DB 0
PIL_RxLen:      DB 0
PIL_RxBuf:      DS 64,0


; ############################################################################
; PART 2: binary layer
; ############################################################################
; ============================================================================
; pilink_bin.asm  v0.1  -  binary request/reply layer over the Pi UART
; Uses the text layer above (PIL_Init, PIL_Put, PIL_Get, PIL_Drain, PIL_Quiet,
; PIL_SendStr, PIL_FRAMES).
;
; The Z80 uploads svc.py (below, as a heredoc) to /tmp on the Pi through the
; shell, starts it, and from then on talks frames:
;   request  A5 type seq lenL lenH payload s1 s2
;   reply    5A status seq lenL lenH payload s1 s2
;   s1,s2 = running sums over type..payload (s1+=b, s2+=s1, mod 256)
;
; PIB_Start    Upload + run the service, wait for its hello.  Carry = failure.
;              Call PIL_ShellSetup first (echo off).
; PIB_Call     A = type, HL = payload, BC = length.  Reply payload is left in
;              PIB_RBuf, length in PIB_RLen.  Carry set = failure, A = code:
;                1 send timeout   2 reply timeout   3 bad checksum
;                4 wrong sequence 5 service status <> 0 (see PIB_RStatus)
;                6 reply longer than PIB_MAXPAYLOAD
; PIB_CallT    frames the last call took.
; Types: 0 PING (echo)   1 ADD32 (8 bytes in, 4 out)   2 QUIT (shell returns)
;        3 SETBAUD (used by PIB_SetRate)
;        16 TERRAIN_P1 (16 bytes in: terrain.Req; T4 stub on the Pi: 1512 patterned bytes out)
; PIB_SetRate  A = 0..5 = 115200 230400 460800 921600 1500000 3000000.
;              Switches Pi and Next UART together and proves it with a PING.
;              Carry set: 8 = the rate failed but the link is back at 115200,
;              9 = the link was lost (restart), other = request error.
;              The Pi returns to 115200 by itself after 2 s without a good
;              frame, so a failed switch cannot strand it.  The prescaler
;              table assumes the video timing in NextReg $11 (bits 2:0).
; ============================================================================

PIB_MAXPAYLOAD   EQU 1512       ; T4: one TERRAIN_P1 reply (36 rows x 42)
PIB_TIMEOUT      EQU 200        ; frames to wait for a reply to begin
PIB_BYTE_FRAMES  EQU 10         ; gap allowed inside a reply
PIB_HELLO_FRAMES EQU 500        ; python start-up on the emulated Pi
PIB_PFX_LEN      EQU 6          ; PIB_PostH: bytes of prefix (a PUT_BLOCK header)

PIB_Start:
        ld      hl,PIL_QUIET_FRAMES
        call    PIL_Quiet
        ld      hl,PIB_SvcSrc
        call    PIL_SendStr
        jr      c,.txfail
        ld      hl,PIL_SETTLE_FRAMES    ; let cat finish and the shell settle
        call    PIL_Quiet
        ld      hl,PIB_StrRun
        call    PIL_SendStr
        jr      c,.txfail
        xor     a
        ld      (PIB_Seq),a             ; the hello frame carries seq 0
        ld      hl,PIB_HELLO_FRAMES
        ld      (PIB_WaitFrames),hl
        jp      PIB_Recv
.txfail:
        ld      a,1
        scf
        ret

; ---------------------------------------------------------------------------
PIB_Call:
        ld      (PIB_Type),a
        ld      (PIB_TxPtr),hl
        ld      (PIB_TxLen),bc
        ld      hl,(PIL_FRAMES)
        ld      (PIB_T0),hl
        ld      a,(PIB_Seq)
        inc     a
        ld      (PIB_Seq),a
        call    PIL_Drain
        ld      a,$A5
        call    PIL_Put
        jp      c,.txfail
        xor     a
        ld      (PIB_S1),a
        ld      (PIB_S2),a
        ld      a,(PIB_Type)
        call    PIB_SumPut
        jp      c,.txfail
        ld      a,(PIB_Seq)
        call    PIB_SumPut
        jp      c,.txfail
        ld      a,(PIB_TxLen)
        call    PIB_SumPut
        jp      c,.txfail
        ld      a,(PIB_TxLen+1)
        call    PIB_SumPut
        jp      c,.txfail
.pl:    ld      hl,(PIB_TxLen)
        ld      a,h
        or      l
        jr      z,.sum
        dec     hl
        ld      (PIB_TxLen),hl
        ld      hl,(PIB_TxPtr)
        ld      a,(hl)
        inc     hl
        ld      (PIB_TxPtr),hl
        call    PIB_SumPut
        jp      c,.txfail
        jr      .pl
.sum:   ld      a,(PIB_S1)
        call    PIL_Put
        jp      c,.txfail
        ld      a,(PIB_S2)
        call    PIL_Put
        jp      c,.txfail
        ld      hl,PIB_TIMEOUT
        ld      (PIB_WaitFrames),hl
        call    PIB_Recv
        jr      PIB_Finish
.txfail:
        ld      a,1
        scf
PIB_Finish:
        push    af                      ; keep A and carry
        ld      hl,(PIL_FRAMES)
        ld      de,(PIB_T0)
        or      a
        sbc     hl,de
        ld      (PIB_CallT),hl
        pop     af
        ret

; ---------------------------------------------------------------------------
; PIB_Post / PIB_PostH / PIB_Collect: a request and its reply apart, so that the next request can go out while
; the Pi is still busy with the last (PIB_Call stays as it is).
;   PIB_Post     A = type, HL = payload, BC = length.  Sends the frame and returns when the last byte
;                is out.  Carry = could not send.  It does not call PIL_Drain (that would throw away
;                the replies still to come): call PIL_Drain once before the first PIB_Post.
;                The payload goes out in a tight loop (about 100 T-states a byte) with the checksum
;                kept in the alternate registers.
;   PIB_PostH    The same with a prefix: DE = PIB_PFX_LEN bytes of header, then BC bytes from HL.  The
;                frame's payload is the two together, so a PUT_BLOCK chunk can go straight out of the
;                terrain page with its 6 byte header kept somewhere else (no copy, no big buffer).
;   PIB_Collect  A = the PIB_Seq value the request got (read it right after PIB_Post): takes that
;                request's reply.  Replies come back in the order of the requests.  Carry and A as
;                for PIB_Call (A = 2 timeout, 3 checksum, 4 sequence, 5 status, 6 length).
PIB_Post:
        ld      de,0                    ; no prefix
        jr      PIB_PostGo
PIB_PostH:                              ; as PIB_Post, and DE = PIB_PFX_LEN bytes that go out first
        ld      (PIB_PfxPtr),de         ; (the frame's payload is those bytes, then BC bytes from HL)
        ld      de,PIB_PFX_LEN
PIB_PostGo:
        ld      (PIB_PfxLen),de
        ld      (PIB_Type),a
        ld      (PIB_TxPtr),hl
        ld      (PIB_TxLen),bc
        ld      hl,(PIB_TxLen)
        add     hl,de
        ld      (PIB_FrmLen),hl         ; payload length of the frame = prefix + data
        ld      a,(PIB_Seq)
        inc     a
        ld      (PIB_Seq),a
        ld      a,$A5
        call    PIL_Put
        ret     c
        xor     a
        ld      (PIB_S1),a
        ld      (PIB_S2),a
        ld      a,(PIB_Type)
        call    PIB_SumPut
        ret     c
        ld      a,(PIB_Seq)
        call    PIB_SumPut
        ret     c
        ld      a,(PIB_FrmLen)
        call    PIB_SumPut
        ret     c
        ld      a,(PIB_FrmLen+1)
        call    PIB_SumPut
        ret     c
        ld      a,(PIB_PfxLen)
        or      a
        jr      z,.nopfx
        ld      b,a
        ld      hl,(PIB_PfxPtr)
.pfx:   ld      a,(hl)
        inc     hl
        push    hl
        push    bc
        call    PIB_SumPut
        pop     bc
        pop     hl
        ret     c
        djnz    .pfx
.nopfx: ld      hl,(PIB_TxPtr)
        ld      de,(PIB_TxLen)
        ld      a,d
        or      e
        jr      z,.sum
        ld      bc,UART_TX_STATUS
        exx
        ld      bc,UART_TX_STATUS
        ld      hl,(PIB_S1)             ; L' = s1, H' = s2 (PIB_S2 follows PIB_S1)
        exx
.w:     in      a,(c)
        bit     PIL_TX_READY_BIT,a
        jr      z,.w
        ld      a,(hl)
        inc     hl
        out     (c),a
        exx
        add     a,l                     ; s1 += byte
        ld      l,a
        add     a,h                     ; s2 += s1
        ld      h,a
        exx
        dec     de
        ld      a,d
        or      e
        jr      nz,.w
        exx
        ld      (PIB_S1),hl
        exx
.sum:   ld      a,(PIB_S1)
        call    PIL_Put
        ret     c
        ld      a,(PIB_S2)
        jp      PIL_Put

PIB_Collect:
        ld      hl,PIB_Seq
        ld      b,(hl)                  ; the newest request's number
        ld      (hl),a                  ; PIB_Recv checks the reply against PIB_Seq
        push    bc
        ld      hl,(PIB_CollectFrames)
        ld      (PIB_WaitFrames),hl
        call    PIB_Recv
        pop     bc
        ld      hl,PIB_Seq
        ld      (hl),b
        ret

; ---------------------------------------------------------------------------
; Receive one reply frame.  First byte may take PIB_WaitFrames.
PIB_Recv:
.sync:  ld      hl,(PIB_WaitFrames)
        call    PIL_Get
        jp      c,.to
        cp      $5A
        jr      nz,.sync
        xor     a
        ld      (PIB_S1),a
        ld      (PIB_S2),a
        call    PIB_GetSum
        jp      c,.to
        ld      (PIB_RStatus),a
        call    PIB_GetSum
        jp      c,.to
        ld      (PIB_RSeq),a
        call    PIB_GetSum
        jp      c,.to
        ld      (PIB_RLen),a
        call    PIB_GetSum
        jp      c,.to
        ld      (PIB_RLen+1),a
        ld      hl,(PIB_RLen)
        ld      (PIB_RCnt),hl
        ld      de,PIB_MAXPAYLOAD+1
        or      a
        sbc     hl,de
        jp      nc,.len
        ld      hl,PIB_RBuf
        ld      (PIB_RPtr),hl
.rl:    ld      hl,(PIB_RCnt)
        ld      a,h
        or      l
        jr      z,.rsum
        dec     hl
        ld      (PIB_RCnt),hl
        call    PIB_GetSum
        jp      c,.to
        ld      hl,(PIB_RPtr)
        ld      (hl),a
        inc     hl
        ld      (PIB_RPtr),hl
        jr      .rl
.rsum:  ld      a,(PIB_S1)
        ld      (PIB_C1),a
        ld      a,(PIB_S2)
        ld      (PIB_C2),a
        ld      hl,PIB_BYTE_FRAMES
        call    PIL_Get
        jp      c,.to
        ld      hl,PIB_C1
        cp      (hl)
        jp      nz,.ck
        ld      hl,PIB_BYTE_FRAMES
        call    PIL_Get
        jp      c,.to
        ld      hl,PIB_C2
        cp      (hl)
        jp      nz,.ck
        ld      a,(PIB_RSeq)
        ld      hl,PIB_Seq
        cp      (hl)
        jp      nz,.seq
        ld      a,(PIB_RStatus)
        or      a
        jp      nz,.stat
        ret                             ; carry clear
.to:    ld      a,2
        scf
        ret
.ck:    ld      a,3
        scf
        ret
.seq:   ld      a,4
        scf
        ret
.stat:  ld      a,5
        scf
        ret
.len:   ld      a,6
        scf
        ret

; A = byte: add to the running sums, keep A and all registers
PIB_Add:
        push    af
        push    hl
        ld      hl,PIB_S1
        add     a,(hl)
        ld      (hl),a                  ; s1 += byte
        inc     hl
        add     a,(hl)
        ld      (hl),a                  ; s2 += s1
        pop     hl
        pop     af
        ret

PIB_SumPut:                             ; sum then send A
        call    PIB_Add
        jp      PIL_Put

PIB_GetSum:                             ; next byte (summed); carry = timeout
        ld      hl,PIB_BYTE_FRAMES
        call    PIL_Get
        ret     c
        call    PIB_Add
        or      a
        ret


; ---------------------------------------------------------------------------
PIB_REVERT_FRAMES EQU 150       ; 3 s: longer than the Pi's 2 s fallback
PIB_SWITCH_FRAMES EQU 3         ; 60 ms for the Pi to apply its new speed

PIB_SetRate:
        ld      (PIB_RateIdx),a
        ld      l,a
        ld      h,0
        add     hl,hl
        add     hl,hl                   ; index * 4
        ld      de,PIB_RateTab
        add     hl,de
        ld      a,3                     ; SETBAUD, payload = the rate (u32)
        ld      bc,4
        call    PIB_Call                ; answered at the old rate
        ret     c
        ld      a,(PIB_RateIdx)
        call    PIB_SetPrescalerIdx
        ld      hl,PIB_SWITCH_FRAMES    ; the Pi needs a moment to change its own speed
        call    PIB_Wait
        ld      a,0                     ; prove it: a 16-byte PING at the new rate
        ld      hl,PIB_RateTab
        ld      bc,16
        call    PIB_Call
        jr      c,.revert
        or      a
        ret
.revert:
        xor     a
        call    PIB_SetPrescalerIdx     ; Next back to 115200 at once
        ld      hl,PIB_REVERT_FRAMES    ; Pi falls back after 2 s of silence
        call    PIL_Quiet
        ld      a,0
        ld      hl,PIB_RateTab
        ld      bc,16
        call    PIB_Call
        ld      a,9                     ; link lost
        jr      c,.lost
        ld      a,8                     ; rate refused, link recovered
.lost:  scf
        ret

PIB_Wait:                               ; HL = frames to wait
        call    PIL_SetDeadline
.w:     call    PIL_Expired
        jr      nc,.w
        ret

; A = rate index: program the Next's Pi UART prescaler for it.
PIB_SetPrescalerIdx:
        ld      l,a
        ld      h,0
        add     hl,hl
        add     hl,hl
        add     hl,hl
        add     hl,hl                   ; index * 16 (8 timings * 2 bytes)
        ld      de,PIB_PreTab
        add     hl,de
        push    hl
        ld      bc,NEXTREG_SELECT
        ld      a,$11                   ; video timing
        out     (c),a
        inc     b
        in      a,(c)
        and     7
        add     a,a
        ld      e,a
        ld      d,0
        pop     hl
        add     hl,de
        ld      e,(hl)
        inc     hl
        ld      d,(hl)                  ; DE = prescaler (14 bit)
        ld      bc,UART_RX_DATA         ; write side of $143B = baud rate
        ld      a,e
        and     $7F
        out     (c),a                   ; low 7 bits
        ld      a,e
        rlca
        and     1
        ld      l,a
        ld      a,d
        add     a,a
        or      l
        and     $7F
        or      $80
        out     (c),a                   ; high 7 bits, bit 7 set
        ret

PIB_RateIdx:    DB 0
; @@RATES-BEGIN@@ (generated by build.py from the table in build.py: do not edit down to the END line)
PIB_RateTab:
        DB $00,$C2,$01,$00   ; 115200
        DB $00,$84,$03,$00   ; 230400
        DB $00,$08,$07,$00   ; 460800
        DB $00,$10,$0E,$00   ; 921600
        DB $60,$E3,$16,$00   ; 1500000
        DB $C0,$C6,$2D,$00   ; 3000000
; prescaler = clock / baud for each video timing 0..7 (timing 7 = 27 MHz HDMI, not verified)
PIB_PreTab:
        DW 243,248,256,260,269,278,286,234   ; 115200
        DW 122,124,128,130,135,139,143,117   ; 230400
        DW 61,62,64,65,67,69,72,59   ; 460800
        DW 30,31,32,33,34,35,36,29   ; 921600
        DW 19,19,20,20,21,21,22,18   ; 1500000
        DW 9,10,10,10,10,11,11,9   ; 3000000
; @@RATES-END@@

; ---------------------------------------------------------------------------
PIB_StrRun:     DB "python3 /tmp/svc.py",10,0

PIB_Seq:        DB 0
PIB_Type:       DB 0
PIB_S1:         DB 0                    ; PIB_S2 must follow PIB_S1
PIB_S2:         DB 0
PIB_C1:         DB 0
PIB_C2:         DB 0
PIB_RStatus:    DB 0
PIB_RSeq:       DB 0
PIB_RLen:       DW 0
PIB_RCnt:       DW 0
PIB_RPtr:       DW 0
PIB_TxPtr:      DW 0
PIB_TxLen:      DW 0
PIB_WaitFrames: DW 0
PIB_T0:         DW 0
PIB_CollectFrames: DW PIB_TIMEOUT      ; how long PIB_Collect waits (a program may lower it)
PIB_PfxPtr:     DW 0
PIB_PfxLen:     DW 0
PIB_FrmLen:     DW 0
PIB_CallT:      DW 0
PIB_RBuf:       DS PIB_MAXPAYLOAD,0

; A program that keeps the Pi link in a banked page defines PIB_SVC_PAGE: the service text then goes to that
; page, mapped at slot 0 ($0000), so that the code page does not carry it.  Whatever follows is in that page.
PIB_PageEnd:
        IFDEF PIB_SVC_PAGE
        MMU 0, PIB_SVC_PAGE
        ORG $0000
        ENDIF

; The service source, sent to the Pi as compressed base64 that the Pi unpacks into /tmp/terrain.c and
; /tmp/svc.py (generated by build.py from terrain.c and svc.py).
; @@SVC-BEGIN@@ (generated by build.py from svc.py: do not edit down to the END line)
PIB_SvcSrc:
        DB "cat > /tmp/s.z <<'EOF'",10
        DB "eNq1WnuT2kiS/59PoYmLaaSmwJJ4NqB2eDz27cT5ZjbGu7d3QbCEQOKxLSQsiUY6t7/7/TKrJCSa",10
        DB "9nhvZ+xuVMrKyspX5aPolZtq99qrdH94lfpx7O7CzkqbTpvvfnnfbKT5wff8tXYMk90m9D1ttXVj",10
        DB "7TialDNVeFKBlyuSbRSn2tEaVNYwKKmCSvRdCOSuPWn8G8C70Nf+9tPPmm2a5fuvv/zto2YPyve3",10
        DB "v3zAu9VIUjfdrbRVFCa8neb5h3SbzAh/7ny2RU8MxEhYprBsYfWENRDWSNg90cWULfoDMbTFHYD2",10
        DB "QDSswUDYtolpoIxM0QV2Fyg9E8h9YINMfzj4MrnYdqR9Orox9Dgb9LEpCIiu6PPGd8KyKlsPhXUn",10
        DB "aAdb2F1iA9vaQ2HfiUbXJJ66XdEFc9h3KLoj0b0TPYsY7XVFrwcmRA/sDAUY7N2JPtixBDGG7Xqi",10
        DB "3yd58NPoD0V/JPp39DMw+cfiH7v46RY/vYufZ8JBp0nqH5KZPYRslpJtSJLZJBNJA1FGzPodMQc+",10
        DB "sAX0OrLEnQ21ml1oAdJDRAsiWODEGpIqoAVzdN4xGcGxwkU6s/uDeQmFegM39C6AYOu0C2fwk1v8",10
        DB "nifIk2Lf9fIa6jJ4mHUH81nPvKsS6draMktoRixz+dy6jz4N6su9We/qYi/DhFh6uXxs8biiv6Wn",10
        DB "vNIyoUKoGYJbMLY1gp8NoDn4Wr9niuGAPBVAq1dVS+llSy/YbbapogPl8f8+/x/Q/y81Nex3cRzF",10
        DB "NYaTzBRJbpawx2hHh2+X6jQyPjdo3U48TBrrKNZ3jjnZTS17NNm1Wmry0dlNnUHvdeHxu/m4GAKx",10
        DB "vSP52Ya7uaMnI+OxfG9hXsL09qMxaXyp7AHb1vboDiQHD5h9mNrDyQMmG7u1vrt3pDc+zI3HloPQ",10
        DB "w75Bmx15sy8Ntr5j0RDKv4WXeNFJyRf76TEOyXMmXxosfJKH6baQnlSUiVzunWPvfArnmuS0OYEy",10
        DB "gDIGZcws4W8dxCmzpevZbb/bym/tO+P7u6Fx27UI9vfcuOlaxq01nDD2ChRIDmATct/43jKtac9Y",10
        DB "EcN+kPgaT7bs29z4fnQ37WLGPs9sp3bXNAHrThrk/jk5fysj6a2BoW+f9NV0avUMVu8XVubhmOrS",10
        DB "0QU/cn5E67Uo/OrWY1Dgh0qkROzE7SHDb47fLTgHTpIy48v8xsxGkBi4GDtmNnz//j2M7NAUJLVb",10
        DB "+jLDYNLAErLKrYHjk8wnh8zRbujE0Djncc7jLY+3NG58IUk/S2rfD4zbAVHDoEoNZ7kkh9NbksuT",10
        DB "khyfYqZHPENYxwHDkMlZZhOI5SxzPLYwBiMQBlh+etKhBB4A0ML4foQg9fSkYeV3WMqjHKOcMb5z",10
        DB "8LqFIiSphvIuq+7bIMO+DQFmRBa+Sg474VVqn3KtOTmbbZH4bt10hX0utSN21QNLcYp3lJqiw2Fm",10
        DB "b2GySUPqi5TQkOoiRTSUthwSts5JJQbuT1HsMTsnyc6pYGeZOafs/n6AGOqcchpcMR85r9zmO0cq",10
        DB "VfIi1SqZIcUaxfaKY/WqRNFP+c2gC7q9ln7KaDi/YHPjpyedFJgJ+iQesbUMheQE5whQHp5yEyki",10
        DB "YmSL5DQyCpVymBsX23BAX+yPAR08besGa97OVSrZO7xMd6fm67Y7drGc8A7qnOIfTdOy272BA4Uj",10
        DB "9N64v+8bJS+0UiKb7YMxPlT257iVRovE3R8Cnxl4pN1vE/5cS5Efy3N6m8Atbtf4kLTh8wA9wlBs",10
        DB "ltvk3rHu7hgPz0vMtQNSUPR0al/oIPDjA+/uCs5y/Em7s4KUqMs2CU+6Cf2N493fW32pi5g3B9Ao",10
        DB "UM22R/KXOgLyyIA4LRrf2P0+vRDMKJfG5dK4VJ2EuK24ajNigJPnIvAffWm1It9VGKNXyi8v8Aag",10
        DB "N7XM0otsSqQ+rOq1AZ0iERivrfH5DIHCa7tNKGO7JenWNJis3MBfbGLXY4Y2KJKIg1OFMVMsnZPM",10
        DB "HRuHECRvpykMu3S09mkCrL8je3Ag25RG35SMb4wair4hFd47trFx+hZiFdgHUOp3SbqWGBTLl7A6",10
        DB "1H120EFNtIp/8vBSvE1w9BdJEB2kk25Nk11ka6mnaUlxffmg9FM1YUU7Kr1ZZhtEDHHyjdbzWdNS",10
        DB "s6FxaXrgrhbJKvb9cJFLZnzyBlGeZR6t3P1CjtCr7P43CpUhvB0yCEUVgzHaPFQU3GX06JOZqG4g",10
        DB "M4XHvfD8UHxSqZ4Wk7XOROTK9pngRBJRFiJEHMkuSkGDF9EQ9QMIy7BCwFt4K3ZxmPn7e1tuBQBi",10
        DB "HD0smRGWDvqt5T1YWbbbXEER0nQKyzqgZ3zGR9uRoMmnJ8c60oDZ+HRPLvHJweekkTvM4mvJv1SO",10
        DB "FODTuAprSRgt0BOyCpkmL70mn1o4IDlRfo3fcX5hp/gY6mVZEgt8RMeUvWOv4gr0lSnXjmfm/Amf",10
        DB "1py9VGAqL6dsnurKKXmw3XAT+E5MpfrJ50I0nvUxDtXYouK9dIOS0oApDdUmSs5ydsSzd9V94uhE",10
        DB "CRkqlKUoLMIlNqZVHtojbmSmyhExlfMsh1VQQd45T0pJrFIUMiu2oCAdnabU6NJA1qOFNzuq4cAE",10
        DB "tTTBuvATS8W40JFVOeuEzv5crBIF0xnYGvQMnpA68TDnnLMeZ7wkNIS3ipJL+CpR+W7lZWU0J28g",10
        DB "ZESRLmzlFaZqF3PYgOeKXFkuJZPDw40WoSDQ3jI+aBeYeQUzl5jYqIJJ6Rv9Uz6ja4O5SLZqkPKz",10
        DB "Zc+r5ROBKs1IJtZoCXKxzkWYiTAXmSVyS3AyEasgATXX8yUnFOEoulFk26LxR+l8ztMoqG/wsya2",10
        DB "K9Bc3ID6zZp4DDMna+nrDKffHhkTykHZPeVmTFBqboS5k+fAyCsYucTIJUZmOZlDw9fZOGvB3LmF",10
        DB "JRKS52OsBgx8OlwokWQU3rtcw4N1BbbqcNMq0a0qunVGr8Idrgz4o9AIGwiiCwWV+imhckAqYL06",10
        DB "1VRdySJV/SJryEAPGzg688H2gQ+hAbrp8gGkORw/NpGjc6uIQzCYU0YbGU+8zbm7YuyuwjYVXL5h",10
        DB "6hbNZl50mvWEshUyh8j8UeQOnONtga+cpHTqQ9aSDlw67yFvSUf9cs0XuX+eO0xw2rVfU0YeE2Gd",10
        DB "QTdDcirEQydFOKQhO7ZF7+zqX3HwlSOJi0PsP9J4DkdPGUgHg/QCHWI/A5E53YVHn4GMLeE8XMma",10
        DB "CSslkEarqgp0xapUvc4E0OeuWsBs2Qad25ek/9xAGqBgdksgtJi7W3vu5NxFPZ8pFSWbYJV6KFAq",10
        DB "pIsyZemVrc0hM7m3OeQmZ51AdhFBpdWB6Uy4kCEbAz2gzseg1gcWrE3kPHGlL6YumtvdshPiplh1",10
        DB "QtwU1zqhcxPkcQ8UnHug4GoPBOpcYTwTiVuFTD7yWnyj8MbHuBqbHq9GrEeKWCpgQRQVrD4jQtnD",10
        DB "yToremoVoj7nEp4zXEUne1iNThKA2EQAJeo5gijrkBgkAniFti9gFgHLYNJ4YZ11daFlXAtD9WZr",10
        DB "6a4evDg6PK9NlF+oqkRm7KtViZy6qEpkN/1SHSBO+ctVgDLtGUGWKVZRpxyqJYQsUqy769XQv1z0",10
        DB "8PLlOdWjNaeZFmmFmgajTRqfTgdn5LyCnBfIeYGcF8iVcqpe9ljmlaKnvGe9Vva8WMRc1EHXS5qr",10
        DB "ldHvUOVEFa0VVQ1XMLX3HmwQ5ZeY+QVmLjEvyicY5jcLJ9jjhZLpWqlEnu/A91s6xdQWlG2UgfVq",10
        DB "8ObSSBpz6Sa+6ouw7t4ZqemkuC4oQldxRIt02Y6K8wn3aEe5YTRaz5BRYh3yaxNl0q1SaREVg+oV",10
        DB "pdhE6jMhNfJjIB/s5Opmkrzs6q7qrnH7HeoNlpKrDZ3KDektnPhqCZHQnspLfXJaUIlmnNyuFRmS",10
        DB "TfbM6bRnPCs3/qjqgvz1jywvvpMVw+d/qawYUk1xraiYTruysGDNXhQHX2T4fkj0i9vw8i7cQm+f",10
        DB "2Pio3bGGSkJM48C06EKXrQzObEDsVmKp97IASawnTFCsK+94rWsJRaFTKxwLan9NY1Lg779pgXVe",10
        DB "sLyasvhyyakt4BNJWUTq+eaGc4lSenHnM2lIpQSZU9xhPk9bHM2v5kIqzW3E9+spS+a0IK+Rrqe9",10
        DB "GulaLr0k/SzjralSo4rk6SlQpclZqi+NMsOzQs53iRzhLNOoVI7vfnnfWJ2/Pk8eV51DXn53vtsf",10
        DB "6GvuKBFa4gf+KhVautv7+PTj/Y7AaZo3/vTu13eaA6zOwU23HW8Xh+7e14t3d5nQU18s1rvAXywQ",10
        DB "7NI4Hzc0RV19Zd/wsxWCgfYTQ9/R1QJw1CTI/xyFfuPjr28rO/0j2oU67S60ZvnFf9NovH3z9k/E",10
        DB "UfNVdEhfHXbBLnxoNt7+x/uCzPsPb/79I170WbMdRkmKqLVsgkh7HUbt5XEXoDMo31OErHYQRYe2",10
        DB "t0vSeLc8pn4b+2PHMGnOhTabG43/fPPfH979DJK2OTAbP7z5SPtbVp++9v/hzV9/pN0+y/dxob3O",10
        DB "DxIgNLtr9moTEiC03sAc1SYkQDS0O9sa1GYkQGhW36R/1V0kRGhd83JKQb406A8YVg+656auQaZZ",10
        DB "a6QuBH36Jk2C4SODHua0R8iCWbQCqZ/IOXFGM4BRlPiMMHvUbjRED4GF9/faCNpC+AANE09bPhGL",10
        DB "tEyDnYkE7cEICEZaS8sMuZ6gNkNtQBGSCnB9t8SCs9rYhERSXrFAcDqQXDVUXd9pt9oQxLqKlsGM",10
        DB "7IiRGNWRr1t9HERJah2TU1MhfeTj8EloBzcPItcjwsvIy8FbwUMVizRTYBaaqMGkUsCGglxKZGb9",10
        DB "NzzPm7TITjQyGqvATRLt4+MKDBCLiwVdzS0WOg7r2mA1YtCBcxeOryCHOFpdgB530hLyjQTwyZsL",10
        DB "QGpWp5dp9e1whLBVQLj2fa8GYElqFI4J6cvslJCY5t+7qEtKJiI6w83zkrXSsAuj5rpRTHgQ43Jt",10
        DB "6J+W7rHGxCaKau9QXsk3/0lP6sbpgk6/d1agilFbN9lCjTVtUCTs0AdzQqQ57mAsw5tGcWrvPvgI",10
        DB "iDgmQvMzxI9F9OD8JT76BiMc6NTApM1XnRMFnFPT6KyCKJE0VUR8x49dFDJRjwMbgnWzstODT9pU",10
        DB "XHb2Xl9n0giXIBovQZVub3XD6Gz9zNtt/CTVjdkYGemlbSTFZtasWUPyqk4Vtmo3ASBUgIFByAgd",10
        DB "RXxmgRNdLTc4nEjVR8QM71Nzt24JYQ9DZtf1ipq1dqF+AwcXiYzQ5Vk52z0rbGhIs/JepT03QbR0",10
        DB "AwpfFe0pI6/oL7mSkgV5bCSw8/bHDx9KQaooHfk3FwyTGaacQSF2ZlAjo7+k7OfHtFilnJoEqYh2",10
        DB "6Z7JcUlH2k+Sr5zw6pk+bZGKy4M/5XjESbFiJCaxS5gGc7kO3A0fUkKcqcXzkn8QaiHn0XuhWO0T",10
        DB "6aNkrvPju//6+a8fPvBUlc0Kyp/ZcWfNzWrFGfgXmx/J1o19T+bkP//0tjmHx0l+WhqSeNQUpZeS",10
        DB "Kx5wlAGC/88F74bT7aFdRjjGAEWRGsGRnU/GmZ9CRxQkrpsKQZq0TAY5REFQMcW6SuI70NCQS0op",10
        DB "O4xt1BRaum6xlhEldBV5YARUxjWF4mjF/iFwV75+Rd6qg5ZEK4ftQkrrt6S8EKpk58pRuyL/+J8+",10
        DB "zaxViyVDdhXaHu0nUTnH24Mfrxer6BgiBtW2xem5fpZh7PMxRvsJ7hZUxoUbML9egwwneXbw6uk9",10
        DB "sHZAfi81cjG5pClO4wbpxTY1ecF+xtjTMqpc0QcKYkOGK6pfj2kndk+zccjhF+vGxZR0A2txyEH4",10
        DB "Wabao94d9PtdVBBnbdZVAq0WCqWvzivVWCz1u/WDIDq7rZqU1Q1qRPwsm7/++D9NZQ5K5cogRXGo",10
        DB "pesXzVFmaoQCwm8UBlhyIpdxh0KhNFYhMVZ01rvQ083sTd9QiqfAJJ3ojLQKkP1ltNWWMOZDiXtf",10
        DB "4Hp+UOLPxjJAKVsVYAOU++M6EdRqFW5mnBnZfCWoS0HH7g+g3BLWK8iHYEA2AeqgQmroQOq1q0pB",10
        DB "KMG4wqPFRLTiG4kXGKZCNbxgulZ2lgStcZ9w54Uii4KRTuUFKiOOhxL9CufWP815HUFSLgMB12Bl",10
        DB "liDOwRf6ano9FK+9caHU9Bxy6myZRQXOTPlBgWtx+gppOJLLXBl5Ous42i+k8IeZOe6hb2sGuzQN",10
        DB "fCXY8hpibzx6hniVEV13qUCnAl/+fQn/jUknjRSpXoXKBc/2V+Qr1V4tdFUlUXGDM7HuWQE9STeW",10
        DB "sf5StEupQIAx0fpwv6ryxVe0/qzSpvU8UUa0i/W9C6nObPfObFdPvMyZL6unEh3PqrYropFNVEtW",10
        DB "5ibBYVTlJcFt31wJ1Ko0NC8SrK3maGxcxy1olgu4L/q2NXq1b3r1Stu7mTyLBRnjGzatpIpz01Vm",10
        DB "huvrK+7GHVnhbJUzNjgbyxp8xXlrzfflQR0+J3Jp8kpqp1JKkfuaY6rsWWz3oiP2rxQ2Mn/bL7oo",10
        DB "MrzkGCdEtwZwHNP4Tb6/iVmhWX8Av9bds1Dw24xunkWKyknnskb9Je+Go6hdDY5CI6BdD63GVxRQ",10
        DB "BrffVeyREvu+TAH/f7HjWs13TL9ZbAnsjQd14GE2GAMSokgbXNUMh+GKnM8Kh/qNyzfWg+t6Pfj7",10
        DB "KLygUCNwgVZQi5NK26Auh55fDF25GbpyNVTuXKFWVBRVmoCVd5J14q2rxSsr6lwQQyy+9kt8VKVF",10
        DB "5SvL1+KO8kFeRZ/iXcqFUrEVPTVZ/s4eUMtIMmlyoFKakiSRIoziGjZdbXzoO411aoJcFJWY5Cw8",10
        DB "I/Q5wfrPYOfVSbG6vJjv/OXtxzc//vrmp5+F5sr7yz1iJ7eBUeCVNwOqr5Sg6+zQFX8HO6Bh4fdr",10
        DB "/WKVJNnq4+OKzlrSqd6pEYCUmXRkC0K+uHaDgL6tkB6guJFaDqMUBLyiV4YrFciqrpE+5K/Sjnzo",10
        DB "qCPpMl7+UsKEPsoN2tX7OsNQNSdX7tgoLttjZSa6wVcnrs7js3JXOgFfr9GFvXk3KMpuIuxdFOwU",10
        DB "aRIug8+9adLhJssr1gFaBC6oq2gc6SwVxVYxrZgt4ZLjCsPVdhu9S8eskaF+gL+q4CMuhUsurk5l",10
        DB "aC1J8u2QLOPvtc248VxBaOPwnqsrEfKMXcKqKK89vtVxsZb+yFdbLOj7pMWCwlFzsSBHXiyaICVd",10
        DB "mr/D+j831Pqg",10
        DB "EOF",10
        DB "python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write(zlib.decompress(base64.b64decod"
        DB "e(sys.stdin.read())))' < /tmp/s.z | sh",10,0
; @@SVC-END@@
PIB_SvcEnd:
