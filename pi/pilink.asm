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
        DB "eNq1WnuT2kiS/59PoYmLaSQosCQeTQNqh8dj306cb7xh797eBcESAgToGiQsiUY629/9fplVKiS6",10
        DB "7fVc7DkwKmVl5avyVUWv/My4N15kh+OLLEgSP4y6K2M6bb55/7bZyIpjsA42xilKw20UrI3Vzk+M",10
        DB "02iiZ6rwtALXK9JdnGTGyRlW1jAorYI0ehgBuedOGv8CcBgFxt9++91wbVu/f3j/t4+GO9Tvr9+/",10
        DB "w7vTSDM/C1fGKo5SZmesg2O2S2eEP/c+u6IvhmIkHFs4rnD6whkKZyTcvuhhyhWDobh1xR2A7lA0",10
        DB "nOFQuK6NaaCMbNEDdg8ofRvIA2CDzOB2+HVyxXZkfDr5Cew4Gw7AFARETwyY8Z1wnArrW+HcCeLg",10
        DB "CrdHYoCteyvcO9Ho2SRTryd6EA58b0VvJHp3ou+QoP2e6PchhOhDnFsBAft3YgBxHEGCgV1fDAak",10
        DB "Dz6Nwa0YjMTgjj5Dmz8Of9zy0ys//avPE+Vg0zQLjunMvYVujtLtljRzSSfSBqqMWPQ7Eg5ygAXs",10
        DB "OnLEnQuz2j1YAdpDRQcqOJDEuSVTwAr26MIxHcGxokU2cwfDuYbCvHs/Wl8BIdY5jGbwkxb+XybI",10
        DB "k5LAXxc11OX+YdYbzmd9+65KpOcayzylGbEs5HPnPwY0qBE8hEkSJ7V1aW6LtLA17DEOyY3DzKSR",10
        DB "9blB60LxMGls4sQMPXsSTh13NAnbbTX56IVTb9h/WfpOOB+XQyB2QhKBrRHOPTMdWY/6vY15CTM7",10
        DB "j9ak8bXCA1aq8egNpQQPmH2YureTB0w2wo0Z3ntyXx/m1mPbQxCzlYnZiZl9bbAdPYeGMGIL9l7H",10
        DB "Z6VfEmSnJKI9mHxtsPJpEWW7UnsyUS4KybsA72KKbZoUxJxAOUA5g3IWlvB3HiLebptm3hr02kXL",10
        DB "vbN+vru1Wj2HYH8vrJueY7Wc2wljr0CB9AA2IQ+snx3bmfatFQkc7NPA4Mm22yqsn0d30x5m3MvM",10
        DB "bur2bBuw3qRBjlSQG7Vz0t4ZWubui7maTp2+xeb9ysY8njJTuozgR8GPeLMRZR5orRm0DyKlUuqZ",10
        DB "y+LnodUats1ljoEIIT3w0ozM3LLIMdM5KwJCnmdbn8kj07m3zCfkkzQqJuyVGNowNqkF3BvH+vLF",10
        DB "BCseANDG+H6EoPryRZL4CTQwLtS4YKyfPEULEl6oNtR2OnVnAkV2Jog7Iw5wDvKQiV6p2Or19uRi",10
        DB "q0Ua+HV7fc8oF6YUo8xV2oY80s5fwzMmjYtpGhfbaGFI97oklQxwOMfJmsU5S3HOpTjL3Dvn9/dD",10
        DB "pADvXNDgiYC8P4rNT973bGyV7JXE6lWpYp6Lm2EPdPtt85zTcH4l5jbIziYZMBf0TTKCtcw/5B2X",10
        DB "sNMeq5lIFZGY2qSnlVN+ksPCumLDVXJxOO3J242dv98wO1+Z5ODxMtOf2i87/tjHcsI7quDAP5qm",10
        DB "Za2DdWPnb/HPur8fWFoWWimR7c7RGh8r/DlZZPEi9Q/HfcACPBL3VsrfG6nyI8iOYELrcyuFW7Q2",10
        DB "+JK0EQIAPWKjeFta6b3n3N0xHp7XmBsPpGDo6dS9ssE+SI7M3RdcIvibuLOBlKrLDilPtomCrbe+",10
        DB "v3cG0hYJMwfQKlHtzpr01zYC8siCOm0a37iDAb0QzNJLE7000aaTEL+dVPeMBNiH21222AePgdy1",10
        DB "sshUBKNXSurfkA3A9dSxtRe5VL0C7Oq6A+gU2dd66YwvMQQKL90OoYzdtqRbs2C68vfBYpv4axZo",10
        DB "ixpPEpwrgtli6Z1lwt56hCBlO08p0XlG5zwB1t+RsjmvbfWmb7XgW6uGYm7JhPeea229gYN8BfEB",10
        DB "lPZdkq0lBrJia4ldh7kvDjqsqVbxTx5eq7fdn4JFuo+P0kl3ts0usnPU03akuoF8UM6vbmHFOqqm",10
        DB "OHYHRCxxDqz201nbUbORdb31wF0t0lUSBNGikMIE5A1CxzKPVv5hIUdotcP/iSO1EesQpYWyisUY",10
        DB "HR4qCv4yfgxom6hY0zZFp4NYB5H4pOorLabduhCRKzsXghNJRO0QISIke449sngRDVG0QVimFQK2",10
        DB "4K3g4rHwcF7JCgDkOHo4siIsPRwXlvcQZdnpcNtCSNMpdtYDPeszvjqeBE0+ffGcEw1YjE/35BKf",10
        DB "PHxPGoXHIr6U8kvjSAU+jauwtoTRAjOlXaGtKbTXFFMHAVIQ5Zf4Py6u9ik5RabuBRKBr/iUsXcc",10
        DB "VF6BvXLl2snMnn/BtzNnLxWYKvSUy1M9OSUD24+2+8BLZv05HIi7v2Q2wDhSY6c/nzS0G2hKQ6Z0",10
        DB "q5goPfXsiGfvqnyS+EwFGSaU/R92hPtaTKs6dEDeyG1VI8BY6eGUVFB3LpNSE0erQtsKFpSk4/OU",10
        DB "zmk0kE1g6c2eOsVhgjry/abqJ5TjIk+2wmwTiv25WKUKZjKwPexbPCFtssacd6l6XPHSyBLrVZxe",10
        DB "w1epqnerda6zOXkDISOLuNirdblVnXIODHiurJV6KW05TbQJBYm2xfigXWIWFcxCYoJRBZPKN05B",10
        DB "xYxOvXOR7tQg42fbnVfbJwJVTgC52KAPL8SmEFEuokLkjigcwcVErPYpqPnrQEpCGY6yG2W2Hc6t",10
        DB "O5zUdZ0+5uIGnw2JXYEW4gbUbzYkY5R7edvc5Ih+d2RNqAbl91SbMUGluREVXlEAo6hgFBKjkBi5",10
        DB "4+UeDV/m47yN7S4cLJGQohhjNWCQ0+NGiTSj9N5DegfYKcFOHW47Gt2pojsX9Crc486Av0qL8AZB",10
        DB "daGg0j4aKgdkArarVy3VlSpStS+qhkz02APPZDl4f+BDOHXc9DgAaQ7hx1vkmXw+QxAM51TRRtYX",10
        DB "ZnM50jB2T2HbCi7fMNXCCa8oj3f1grITsobI+lHWDsTxrsRXTqKd+pi3pQNr5z0WbemoX5/zRT60",10
        DB "zj0mOO25L6kij4mwyaCbW3Iq5EMvQzqkITu2Q+/s6t9x8JUniYtjEjzSeA5HzxjoyoPVCjYEPwuZ",10
        DB "OQujU8BAxpZwHq5kz4SVEkijVdUEphJVmt5kAjhcrtrAbLtl6H99XlCUAUpmLQK13HbYcudewSep",10
        DB "pzPaUPLkqUoPJUqFxOdxOgE/pObVyVOfOx2U9NTFV+1oFSlxMI3U0qazHCdJ6OkCgibPUe+ab+p8",10
        DB "wQTlbn20c57WOH0fQBUwEVT1bGtS4h9+aIFDC968f9tYXe4m08dV91joi8nwcKQ7xDgVRhrsg1Um",10
        DB "jCw8BPgOkkNI4CwrGn968+GN4QGre/SzXXcdJpF/CMzy3V+m9DQXi02IFmxhWY0sKcYNQ1FX96GN",10
        DB "IF8hKozfGPqGCh9w1CTI/x5HQePjh9cVTv8dh5FJ3IXR1LeqTavx+tXrP5FEzRfxMXtxDPdh9NBs",10
        DB "vP63tyWZt+9e/etHvJizZieK02y9D5dNEOlsorizPIV7+K1+zxC1nX0cHzvrMM2ScHnKgg74g2OU",10
        DB "NufCmM2txr+/+s93b34HSdce2o1fXn0k/o4zoDvVX1799Vfi9lm+j0vrdX+RAGG4Pbtfm5AAYfSH",10
        DB "9qg2IQGiYdy5zrA2IwHCcAY2/atykRBh9OzrKQX52qDb4dWDufYz36Kt2RhkLiRAulyRYPjIsI85",10
        DB "4xG6YBZn9ixI5Zy4oFnAKE/hjDB7NG4MOLnAwvt7YwRrwctBw8bTlU+EjJGjpTOIBPFgBMSM0TZy",10
        DB "S64nqMtQF1BETgmuc0sdOKsLJqSS8ooFYuhIetVQTTM0WsYtiPUULYsFCUmQBF1NYDoDB2mGSW0S",10
        DB "cmpqPk8cDp+EcfSLfeyvifAyXheQrZShikWWKTFLS9Rg0igQQ0GuNbLzwSueZyZt2icaWShlfpoa",10
        DB "Hx9XEIBEXCyocVwsTATrxmIzYtCFc5eOryDHJF5dgR5DuRPyjRQIyJtLQGZXp5dZ9e14grJVQLQJ",10
        DB "gnUNwJrUKJxSspfd1ZCE5t/6qKFaiJhiuHlZslEW9rGphWmVE2uocb02Cs5L/1QTYhvHtXcYT8vN",10
        DB "v5dkfpItKPrXFwOqHLXz0x3MWLMGZcIufbEkRJrzDsYyvRmUpw7+Q4CEiDARRpAjfyziB+8vySmw",10
        DB "GOFIUYMtbb7oninhnJtWd7WPU0lTZcQ3/AjjiImuObEhWTcrnB4CsqaSsntYD0wmjXQJoskSVOls",10
        DB "YVpWdxfk63AbpDhfzMY4LHyLjaTYzJu13ZCyqqgCq04TAEIFGBiEjNRR5mdWODXVcovTiTR9TMIw",10
        DB "n5q79TSEPQzVzDQrZjY6pfktBK5jsw1lrFz2PS/30JLbyrz0fm738dLfU/qqWE9t8op+Jku1CDJs",10
        DB "JLD7+td377QiVZSuvIZnmKwwegb9wkVAgzb9W8Z+GqblKuXUpEhFtWv3TE9LCukgTb8T4dWYPu9Q",10
        DB "inXgTzkfcVGsbBKTCFOmwVJu9v6Wg5QQZ2rxXMsPQm3UPHovDWt8Into4bq/vvmP3//67h1PVcWs",10
        DB "oPyZHXfW3K5WXIHfu/xAQ5wEa1mT//zb6+YcHiflaRso4nFTaC8lVzwilAGC/88Fc0N0r3EiRTrG",10
        DB "AN2PGsGRvU/WRZ7SRpQknt8qJGmyMm3IMd7vK1uxqZL4CTQM1BKtZZexrZpBteuWaxlRQlfxGoKA",10
        DB "yrhmUIRWEhz3/iown9G36qCaaCXYrrR0/pGWV0ppcZ4JtWf0H//haGarOqwZqqswDjiMEZVLvj0G",10
        DB "yWaxik8RclCNLaLn+VjGZl/CGCcwSLegNi7aQvjNBmQc+85lk5k6dNFDE+WDIc90FzAOXoJIytRD",10
        DB "vegp6yb+mSIbqOMSLLfTWRwLNB5PKs4BfetwMOihE7hYpa4arFMahi5oK11VIu20C/b7+OJ+alJ2",10
        DB "Kej18Fk2P/z6X01lVirJyrBlk2dkm2+aVVdchDThN0pDLrkgy/xBKU0avdQYK7qbMFqbdv5qwDaC",10
        DB "FSnBSGe4IK32qOIyaxpLbMqDxr0vcdfBXuPPxjLRAINSVQm2QHkwrhNBz1WRZsYVzoiqoB4lD3cw",10
        DB "hHE1rF+SjyCAbOZVwEFr2EDatadaOhjBekZGh4kY5bn3GwJTwxldCV1rHzVBZzwg3HlpyLLxo+i6",10
        DB "QmXE8a1Ef0Zy5w9LXkeQlHVAcy+lsz1JDrlmNiMcy9f+uDRqdkkddbHsspNmoYJ9ietwGYpoOJLL",10
        DB "fJlBupskPiyk8seZPe7j/NXch1m2D5Riy+cQ++PRE8RnBTFNnxptatTlrxj8S0Y3ixWpfoXKlczu",10
        DB "d/TTZq82rKojqLjBhVjvYoC+pJvInH2t2rVWIMCYOMLwuVPl/e9Y/UnHTOt5Qme0q/X9K60uYvcv",10
        DB "YlcjXta+b5unkh0vpnYrqtGeqKOVrjGC06iqL4KPb3OlULtyMPkmwdpqzsbW87glTb2Azzc/tsas",10
        DB "nn9evDAOfi5jsSRj/QDTSqm4HJ50ZXh+fcXd+GRVOlslxoaXzXKG33He2iH6OlBvnxK53vJKiaaW",10
        DB "SJH7nmOq6lmy+6YjDp5pUGTJdr/poq79hyT+ITGF4fw/SOrcPUkC/1jQ7ZMcUYlx7mHUX4psOX+6",10
        DB "1bQoDAK69aRqfccAOq39U9UeKbXvdfL/v6udVA9k9AdFP6q2BPbHwzrwOBuOAYnQng2ftQwn4Iqe",10
        DB "T1qG+p3JD3aCm3on+M8xeEmhRuAKraSWpJXGX13vPL3aeeZu55nLHc25Qq3sJao0AdO3inXi7Wfb",10
        DB "VjbUpRWGWnxxlwboR8ueVzau5S3jg7xMPidhxi1SyYqehmx8Zw/oYiSZLD1SE03lkUgRRnmRmq22",10
        DB "AeydJSYdY3y0k5jk+jsj9DnBBk9gl9VpuVpfrXf/8vrjq18/vPrtd2H48gbygKzJB7l4v9Zne3Uy",10
        DB "lKDnxaFL+i444JjC78+d+Kokaa8+Pq4o1tJu9VaMAGTMtCsPH+SLG3+/X/qrB+kBShpp5SjOQGBd",10
        DB "nnbhSiWy6mikDwWrrCsfJjpIuk6X/6lUwh6aQad642ZZqtvknh2MEn3AVdtEd/Aq4uoyPml0pRPw",10
        DB "BRldudt3w7LhJsLrq1adMk3KDfDldJl2+Xi1LtcBWiYumKs8LlIslW1WOa2E1XApcUXg6oEZp5au",10
        DB "XSNDJwH+sYFDXCqXXl1+ytSqSfL9jmzg743tuPHUQDjA4b1QlxrkGWHKptAXFz/quFhLf0RiLBb0",10
        DB "i9BiQemouViQIy8WTZCSLs2/Qv0veubOVg==",10
        DB "EOF",10
        DB "python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write(zlib.decompress(base64.b64decod"
        DB "e(sys.stdin.read())))' < /tmp/s.z | sh",10,0
; @@SVC-END@@
PIB_SvcEnd:
