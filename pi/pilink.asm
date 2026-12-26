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
        DB "eNq1Wntz20aS/5+fAqmrSIA4pAHwIYok5HIc+zZ1vmQr3r29KxaXBRLgYwUCNACKwFn+7vfrnsGL",10
        DB "ohzvbWJLxKCnp6df04+hVm6q3Wuv0v3hVerHsbsLuyttOr1+98v761aaH3zPX2vHMNltQt/TVls3",10
        DB "1o6jSTlThyc1eLki2UZxqh2tYW0Ng5I6qETfhUDu2ZPWvwG8C33tbz/9rNmmWb7/+svfPmr2sHx/",10
        DB "+8sHvFutJHXT3UpbRWHC22mef0i3yYzw585nW/TFUIyEZQrLFlZfWENhjYTdFz1M2WIwFLe2uAPQ",10
        DB "HoqWNRwK2zYxDZSRKXrA7gGlbwJ5AGyQGdwOv0zOth1pn45uDD3OhgNsCgKiJwa88Z2wrNrWt8K6",10
        DB "E7SDLewesYFt7Vth34lWzySeej3RA3PY91b0RqJ3J/oWMdrviX4fTIg+2LkVYLB/JwZgxxLEGLbr",10
        DB "i8GA5MFPa3ArBiMxuKOfock/Fv/YxU+v+Omf/TwTDjpNUv+QzOxbyGYp2W5JMptkImkgyohZvyPm",10
        DB "wAe2gF5HlrizoVazBy1AeohoQQQLnFi3pApowRxVOyYjOFa4SGf2YDgvoVBv4IbeGRBsnXbhDH5y",10
        DB "g99qgjwp9l0vb6Aug4dZbzif9c27OpGerS2zhGbEMpfPrfvo06C53Jv1Ly72MkyIpZfLxxaPC/pb",10
        DB "esorLRMqhJohuAVjWyP42RCag68N+qa4HZKnAmj162opvWzpBbvNNlV0oDz+P+D/Q/r/paGG/S6O",10
        DB "o7jBcJKZIsnNEvYY7ejw7VKdRsbnFq3biYdJax3F+s4xJ7upZY8mu3ZbTT46u6kz7L8uPH43HxdD",10
        DB "IHZ2JD/bcDd39GRkPJbvbcxLmN55NCatL7U9YNvGHr2h5OABsw9T+3bygMnWbq3v7h3pjQ9z47Ht",10
        DB "IPSwb9BmR97sS4ut71g0hPJv4CVedFLyxX56jEPynMmXFguf5GG6LaQnFWUil3vn2DufwrkmOW1O",10
        DB "oAygjEEZM0v4WwdxymzrenYz6LXzG/vO+P7u1rjpWQT7e25c9SzjxrqdMPYKFEgOYBPywPjeMq1p",10
        DB "31gRw36Q+BpPtu2b3Ph+dDftYcauZrZTu2eagPUmLXL/nJy/nZH01tDQt0/6ajq1+gar9wsr83BM",10
        DB "denogh85P6L1WhR+deMxKPBDJVIiduLmkOE3x+8WnAMnSZnxZX5lZiNIDFyMHTO7ff/+PYzs0BQk",10
        DB "tdv6MsNg0sISssqNgeOTzCeHzNGu6MTQOOdxzuMtj7c0bn0hST9Lat8PjZshUcOgTg1nuSSH01uS",10
        DB "y5OSHJ9ipkc8Q1jHAcOQyVlmE4jlLHM8tjAGIxAGWH560qEEHgDQxvh+hCD19KRh5XdYyqMco5wx",10
        DB "vnPwuoUiJKmW8i6r6dsgw74NAWZEFr5KDjvhVWqfcq05qcy2SHy3abrCPufaEbv6gaU4xTtKTdHh",10
        DB "MLO3MNmkJfVFSmhJdZEiWkpbDgnb5KQWA/enKPaYnZNk51Sws8ycU3Z/P0QMdU45DS6Yj5xXbvOd",10
        DB "I5UqeZFqlcyQYo1ie8WxelWi6Kf8atgD3X5bP2U0nJ+xufHTk04KzAR9Eo/YWoZCcoIqApSHp9xE",10
        DB "iogY2SY5jYxCpRzmxtk2HNAX+2NAB0/busGat3OVSvYOL9Pdqfm6445dLCe8gzqn+EfTtOxmb+BA",10
        DB "4Qi9N+7vB0bJC62UyGbnYIwPtf05bqXRInH3h8BnBh5p95uEP9dS5MfynN4kcIubNT4kbfg8QI8w",10
        DB "FJvlJrl3rLs7xsPzHHPtgBQUPZ3aZzoI/PjAu7uCsxx/0u6sICXqskPCk25Cf+N49/fWQOoi5s0B",10
        DB "NApUs+OR/KWOgDwyIE6bxlf2YEAvBDPKpXG5NC5VJyFuO67bjBjg5LkI/EdfWq3IdzXG6JXyywu8",10
        DB "AehNLbP0IpsSqQ+reh1Ap0gExmtrXJ0hUHhtdwhlbLcl3YYGk5Ub+ItN7HrM0AZFEnFwqjFmiqVz",10
        DB "krlj4xCC5O00hWGXjtY5TYD1d2QPDmSb0uibkvGN0UDRN6TCe8c2Ns7AQqwC+wBK/S5J1xKDYvkS",10
        DB "Voe6KwcdNkSr+ScPz8XbBEd/kQTRQTrp1jTZRbaWepqWFNeXD0o/dRPWtKPSm2V2QMQQJ99oP581",10
        DB "LTUbGuemB+5qkaxi3w8XuWTGJ28Q5Vnm0crdL+QIvcruf6NQGcLbIYNQVDEYo8NDRcFdRo8+mYnq",10
        DB "BjJTeNwLzw/FJ5XqaTFZqyIiV3YqghNJRFmIEHEkeygFDV5EQ9QPICzDCgFv4K3YxWHm7+9tuRUA",10
        DB "iHH0sGRGWDrot5b3YGXZ6XAFRUjTKSzrgJ7xGR8dR4Imn54c60gDZuPTPbnEJwefk1buMIuvJf9S",10
        DB "OVKAT+M6rC1htEBPyCpkmrz0mnxq4YDkRPk1fsf5mZ3iY6iXZUks8BEdU/aOvYor0FemXDuemfMn",10
        DB "fFpz9lKBqbycsnmqJ6fkwXbDTeA7MZXqJ58L0Xg2wDhUY4uK99INSkpDpnSrNlFylrMjnr2r7xNH",10
        DB "J0rIUKEsRWERLrExrfLQHnEjM1WOiKmcZzmsggryTjUpJbFKUcis2IKCdHSaUqNLA1mPFt7sqIYD",10
        DB "E9TSBOvCTywV40JHVuWsEzr7c7FKFExnYHvYN3hC6sTDnFNlPc54SWgIbxUl5/BVovLdysvKaE7e",10
        DB "QMiIIj3YyitM1SnmsAHPFbmyXEomh4cbbULpjG4YHaQLxLyGmEtE7FMhUvJG95TP6NJgLpKtGqT8",10
        DB "bNvzevFEoForkok1GoJcrHMRZiLMRWaJ3BKcSsQqSEDN9XzJCMU3im0U17Zo+1E4V1ka5fQVftbE",10
        DB "dQ2aiytQv1oTj2HmZG19neHs2yNjQhkou6fMjAlKzK0wd/IcGHkNI5cYucTILCdzaPg6G2dtGDu3",10
        DB "sERC8nyM1YCBT4fLJJKMgnuPK3iwrsBWE25aJbpVR7cq9Drc4bqAPwqNsH0gulBQqZ8SKgekAtar",10
        DB "U0/UtRxS1y9yhgzzsIGjMx9sH3gQ2p+rHh8/msPhYxM5OjeKOALDOeWzkfHE21S9FWP3FLap4PIN",10
        DB "UzdoNfOiz2ymk62QGURmjyJz4BRvC3zlJKVLH7K29N/Sdw95Wzrql0u+yN3z3GGC0579mvLxmAjr",10
        DB "DLq6JadCNHRSBEMasmNb9M6u/hUHXzmSuDjE/iON53D0lIF0MEgv0CH2MxCX01149BnI2BLOw5Ws",10
        DB "mLBSAmm0qqtAV6xK1etMAF3uqg3Mtm3QsX1J+s8tJAEKZTcEQoO5u7HnTs491POZUlGyBVaJh8Kk",10
        DB "QjorUpZe2dgcMpM7m0Nucs4JZA8R1BodmM6ECxmyLdAD6nsManxgwcZEzhMXumLqobnZLfsgbolV",10
        DB "H8QtcaMPqlogjzugoOqAgosdEKhzffFMJG4UMvnIG/GNwhsf43pserwYsR4pYqmABVFUsPqMCGXf",10
        DB "TtZZ0VGrEPU5l/Cc4So62bf16CQBiE0EUKJWEURZh8QgEcArtH0GswhYBpPWC+usiwst41IYarZa",10
        DB "S3f14MXR4XllovxC1SQyX1+sSeTUWU0ie+mXqgBxyl+uAZRpKwRZpFhFlXKoFxCyRLHuLtdC/3LJ",10
        DB "w8uXVaJHY04zbdIKtQxGhzQ+nQ4r5LyGnBfIeYGcF8i1YqpZ9FjmhZKnvGW9VPS8WMKcVUGXC5qL",10
        DB "ddHvUONENa0VRQ0XMI33PmwQ5eeY+RlmLjHPiicY5rfKJpjjcsF0qVAiv3fg+W2dImobqjbKsHox",10
        DB "dHNhJE25dBNf9URYd++M1HRSXBUUgas4oEWy7ETF6YRzdKLcMFrtZ8gosA75pYky5daptImKQdWK",10
        DB "UmsitZmQEvkxlA92cXUrST52cVd1z7j9DtUGS8m1hk7FhvQVTnuNdEhoT+WFPrksqEQzTm2XSgzJ",10
        DB "JvvldNo3nhUbf1RtQd76RxYX38l64fO/VFTcUkVxqaSYTnuyrGDNnpUGX2Twfkj0s5vw8h7cQl+f",10
        DB "2Pho3K+GSkJM48C06TKXrQzObEDsdmKp97L8SKwnTFCkK+93rUvpRKFTGxwLan1NY1Lg779pgVUt",10
        DB "WF5MWHyx5DQW8ImkHCL1fHXFmUQpvbjvmbSkUoLMKe4vnyctjuUXMyEV5jai++WEJTNakDdIN5Ne",10
        DB "g3Qjk56Tfpbv1lSnUT3y9BSowqSS6kurzO+skOoekSOcZRq1uvHdL+9bq+qr8+Rx1T3k5ffmu/2B",10
        DB "vuKOEqElfuCvUqGlu72PTz/e7wicpnnrT+9+fac5wOoe3HTb9XZx6O59vXh3lwk99cVivQv8xQLB",10
        DB "Lo3zcUtT1NXX9S0/WyEYaD8x9B1dKwBHTYL8z1Hotz7++ra20z+iXajT7kK7Lr/0vzZab9+8/RNx",10
        DB "dP0qOqSvDrtgFz5ct97+x/uCzPsPb/79I1702XUnjJIUUWt5DSKddRh1lsddgL6gfE8RsjpBFB06",10
        DB "3i5J493ymPod7I8dw+R6LrTZ3Gj955v//vDuZ5C0zaHZ+uHNR9rfsgb0lf8Pb/76I+32Wb6PC+11",10
        DB "f5AAodk9s9+YkACh9YfmqDEhAaKl3dnWsDEjAUKzBib9q+8iIULrmedTCvKlRX+8sHrQPTd1DTLN",10
        DB "WiN1IejTt2gSDB8Z9jGnPUIWzKIRSP1EzokKzQBGUeAzwuxRu9IQPQQW3t9rI2gL4QM0TDxt+UQs",10
        DB "0jINdiYStAcjIBhpbS0z5HqC2gy1AUVIKsDN3RILzmpjExJJecUCwelAcjVQdX2n3Wi3INZTtAxm",10
        DB "ZEeMxKiNfN0a4CBKUuuYnJrK6CMfh09CO7h5ELkeEV5GXg7eCh7qWKSZArPQRAMmlQI2FORcIjMb",10
        DB "vOF53qRNdqKR0VoFbpJoHx9XYIBYXCzoWm6x0HFY1warEYMunLtwfAU5xNHqDPS4k5aQbySAT95c",10
        DB "AFKzPr1M62+HI4StA8K173sNAEvSoHBMSF9mt4TENP/eRV1SMhHRGb6ulqyVhl0YNdeNYsKDGOdr",10
        DB "Q/+0dI8NJjZR1HiH8kq++c95UjdOF3T6vUqBKkZt3WQLNTa0QZGwSx/MCZHmuIOxDG8axam9++Aj",10
        DB "IOKYCM3PED8W0YPzl/joG4xwoFMDk16/6p4o4Jyuje4qiBJJU0XEd/zYRSET9TiwIVhf13Z68Emb",10
        DB "isvu3hvoTBrhEkTjJajSza1uGN2tn3m7jZ+kujEbIyO9tI2keJ1dN6wheVWnClt1rgEgVICBQcgI",10
        DB "HUV8ZoETXS03OJxI1UfEDO/TcLdeCWEPQ2bX9ZqatU6hfgMHF4mM0OVZqeyeFTY0pFl5r9KemyBa",10
        DB "ugGFr5r2lJFX9FdcScmCPDYS2H3744cPpSB1lK78ewuGyQxTzqAQqxjUyOgvKfv5MS1WKacmQWqi",10
        DB "nbtnclzSkfaT5CsnvH6mT1uk4vLgTzkecVKsGYlJ7BKmwVyuA3fDh5QQZ2rxvOQfhNrIefReKFb7",10
        DB "RPoomev++O6/fv7rhw88VWezhvJndtzZ9Wa14gz8i82PZOvGvidz8p9/ens9h8dJftoaknh0LUov",10
        DB "JVc84CgDBP+fC94Np9tDs4xwjAGKIjWCIzufjIqfQkcUJC6bCkGatEwGOURBUDPFuk7iO9DQkEtK",10
        DB "KbuMbTQUWrpusZYRJXQVeWAEVMYNheJoxf4hcFe+fkHeuoOWRGuH7UxK67ekPBOqZOfCUbsg//if",10
        DB "Ps2sVYslQ3YV2h7tJ1Gp4u3Bj9eLVXQMEYMa2+L0XD7LMHZ1jNF+grsFlXHhBsyv1yDDSZ4dvH56",10
        DB "D6wdkN9LjZxNLmmK07hBerFNTV6vVxh7WkaVK/pAQWzIcEX16zHtxu5pNg45/GLduJiSbmAtDjkI",10
        DB "P8tUe9S7w8Gghwqi0mZTJdBqoVD62rxWjcVSv1s/CKLKbdWkrG5QI+Jnef3rj/9zrcxBqVwZpCgO",10
        DB "tXT9ojnKTI1QQPitwgBLTuQy7lAolMYqJMaK7noXerqZvRkYSvEUmKQTVUirANlfRlttCWM+lLj3",10
        DB "Ba7nByX+bCwDlLJVATZAeTBuEkGtVuNmxpmRzVeCehR07MEQyi1h/YJ8CAZkE6AOKqSGDqRee6oU",10
        DB "hBKMCzxaTEQrvo94gWEqVMMzphtlZ0nQGg8Id14osigY6VSeoTLi+FaiX+Dc+qc5byJIymUg4Bqs",10
        DB "zBLEOfhCX02vh+K1Py6UmlYhp8mWWVTgzJQfFLgWp6+QhiO5zJWRp7uOo/1CCn+YmeM++rbrYJem",10
        DB "ga8EW15C7I9HzxAvMqLrLhXoVODLvy3hvy/pppEi1a9ROePZ/op8pdrrha6qJGpuUBHrVQroS7qx",10
        DB "jPXnop1LBQKMidaH+1WVL76i9WeVNq3niTKina3vn0lVsd2v2K6feJkzX1ZPLTpWqrZropFNVEtW",10
        DB "5ibBYVTlJcFt31wJ1K41NC8SbKzmaGxcxi1olgu4L/q2NXq9b3r1Stu7mTyLBRnjGzatpYqq6Soz",10
        DB "w+X1NXfjjqxwttoZG1bGsoZfcd5G831+UG+fEzk3eS21UymlyH3NMVX2LLZ70REHFwobmb/tF10U",10
        DB "GV5yjBOiW0M4jmn8Jt/fxKzQrD+AX+vuWSj4bUY3zyJF7aRzWaP+infDUdSuB0ehEdBuhlbjKwoo",10
        DB "g9vvKvZIiX1fpoD/v9hxo+Y7pt8stgT2x8Mm8DAbjgEJUaQNL2qGw3BNzmeFQ/PG5RvrwXWzHvx9",10
        DB "FF5QaBA4QyuoxUmtbVCXQ88vhi7cDF24Gip3rlErKoo6TcDKO8km8fbF4pUVVRXEEIuv/RIfVWlR",10
        DB "+crytbijfJBX0ad4l3KhVGxFT02Wv7MH1DKSTJocqJSmJEmkCKO4hk1XGx/6TmOdmiAXRSUmOQvP",10
        DB "CH1OsMEzWLU6KVaXF/Pdv7z9+ObHX9/89LPQXHl/uUfs5DYwCrzyZkD1lRJ0mR264u9iBzQs/H6p",10
        DB "X6yTJFt9fFzRWUu69Ts1ApAyk65sQcgX124Q0LcV0gMUN1LLYZSCgFf0ynClAlnVNdKH/FXalQ8d",10
        DB "dSRdxstfSpjQR7lBp35fZxiq5uTKHRvFZXuszEQ3+OrENXl8Vu5KJ+DrNbqwN++GRdlNhL2zgp0i",10
        DB "TcJlcNWbJl1usrxiHaBF4IK6isaRzlJRbBXTitkSLjmuMVxvt9G7dM0GGeoH+KsKPuJSuOTs6lSG",10
        DB "1pIk3w7JMv5e24xbzxWENg7vuboSIc/YJayK8trjWx0Xa+kPfLXFgr5PWiwoHF0vFuTIi8U1SEmX",10
        DB "5u+w/g+A5Pn8",10
        DB "EOF",10
        DB "python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write(zlib.decompress(base64.b64decod"
        DB "e(sys.stdin.read())))' < /tmp/s.z | sh",10,0
; @@SVC-END@@
PIB_SvcEnd:
