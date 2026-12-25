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
        DB "eNq1Wntz4kiS/59PoY6LMZIpaEk8jAG5o6cftxPXN7MxvXt7FwRLCCQeayHRkjDStf3d75dZJSFh",10
        DB "3NN7O9Nto1JWVla+Kh+Fl26q3Wmv093+derHsbsNO0ttMml++OVjs5Hme9/zV9ohTLbr0Pe05caN",10
        DB "tcNwXM5U4UkFXq5INlGcagdrUFnDoKQKKtG3IZC79rjxbwBvQ1/7208/a7Zplu+//vK3z5o9KN/f",10
        DB "/fIJ71YjSd10u9SWUZjwdprn79NNMiX8mfPVFj0xEENhmcKyhdUT1kBYQ2H3RBdTtugPxI0tbgG0",10
        DB "B6JhDQbCtk1MA2Voii6wu0DpmUDuAxtk+jeDp/HZtkPty8GNocfpoI9NQUB0RZ83vhWWVdn6Rli3",10
        DB "gnawhd0lNrCtfSPsW9HomsRTtyu6YA773ojuUHRvRc8iRntd0euBCdEDOzcCDPZuRR/sWIIYw3Y9",10
        DB "0e+TPPhp9G9Efyj6t/QzMPnH4h+7+OkWP72zn2fCQadJ6u+TqX0D2Swl2w1JZpNMJA1EGTLrt8Qc",10
        DB "+MAW0OvQErc21Gp2oQVIDxEtiGCBE+uGVAEtmMPTjskQjhXO06ndH8xKKNQbuKF3BgRbx204hZ9c",10
        DB "4/c0QZ4U+66X11AXwf20O5hNe+ZtlUjX1hZZQjNikcvnxn3waVBf7k17Fxd7GSbEwsvlY4PHBf0t",10
        DB "POWVlgkVQs0Q3IKxrSH8bADNwdf6PVPcDMhTAbR6VbWUXrbwgu16kyo6UB7/7/P/Af1/qqlht43j",10
        DB "KK4xnGSmSHKzhD1EWzp821SnkfG1Qeu24n7cWEWxvnXM8XZi2cPxttVSkw/OduIMem8Kj9/ORsUQ",10
        DB "iO0tyc823M4cPRkaD+V7C/MSprcfjHHjqbIHbFvbozuQHNxj9n5i34zvMdnYrvTtnSO98X5mPLQc",10
        DB "hB72DdrswJs9Ndj6jkVDKP8aXuJFRyVf7KeHOCTPGT81WPgkD9NNIT2pKBO53DvH3vkEzjXOaXMC",10
        DB "ZQBlDMqYWcLfOIhTZkvXs+t+t5Vf27fGD7c3xnXXItjfc+OqaxnX1s2YsZegQHIAm5D7xg+WaU16",10
        DB "xpIY9oPE13iyZV/nxg/D20kXM/ZpZjOxu6YJWHfcIPfPyflbGUlvDQx986gvJxOrZ7B6n1iZ+0Oq",10
        DB "S0cX/Mj5Ea1WovCra49BgR8qkRKxFdf7DL85fjfgHDhJyowv8iszG0Ji4GLsmNnNx48fYWSHpiCp",10
        DB "3dIXGQbjBpaQVa4NHJ9kNt5njnZFJ4bGOY9zHm94vKFx44kk/Sqp/TAwrgdEDYMqNZzlkhxOb0ku",10
        DB "T0pyfIqZHvEMYR0HDEMmZ5GNIZazyPHYwBiMQBhg+fFRhxJ4AEAL47shgtTjo4aVr7CURzlGOWO8",10
        DB "cvC6gSIkqYbyLqvu2yDDvg0BpkQWvkoOO+ZVap9yrTk+mW2e+G7ddIV9zrUjttUDS3GKd5SaosNh",10
        DB "Zu9gsnFD6ouU0JDqIkU0lLYcErbOSSUG7o5R7DE7R8nOsWBnkTnH7O5ugBjqHHMaXDAfOa/c5pUj",10
        DB "lSp5kWqVzJBijWJ7xbF6VaLox/xq0AXdXks/ZjScnbG59tOjTgrMBH0Sj9hahkJyglMEKA9PuYkU",10
        DB "ETGyRXIaGYVKOcyNs204oM93h4AOnrZxgxVv5yqV7BxeprsT803bHblYTnh7dU7xj6Zp2fXOwIHC",10
        DB "Efpo3N31jZIXWimRzfbeGO0r+3PcSqN54u72gc8MPNDu1wl/rqTID+U5vU7gFtcrfEja8HmAHmAo",10
        DB "Nst1cudYt7eMh+c55soBKSh6MrHPdBD48Z53dwVnOf6k3VlBStRFm4Qn3YT+2vHu7qy+1EXMmwNo",10
        DB "FKhm2yP5Sx0BeWhAnBaNr+x+n14IZpRL43JpXKpOQtxWXLUZMcDJcx74D760WpHvKozRK+WXF3gD",10
        DB "0JtYZulFNiVSH1b12oBOkAiMN9bodIZA4Y3dJpSR3ZJ0axpMlm7gz9ex6zFDaxRJxMGxwpgpFs5R",10
        DB "5o61QwiSt+MEhl04Wvs4BtbfkT04kK1Lo69LxtdGDUVfkwrvHNtYO30LsQrsAyj1uyBdSwyK5QtY",10
        DB "Heo+OeigJlrFP3l4Lt46OPjzJIj20kk3pskusrHU07SkuL58UPqpmrCiHZXeLLMNIoY4+kbr+axp",10
        DB "qdnQODc9cJfzZBn7fjjPJTM+eYMozzKPlu5uLkfoVbb/G4XKEN4WGYSiisEYbR4qCu4ievDJTFQ3",10
        DB "kJnCw054fii+qFRPi8laJyJyZftEcCyJKAsRIo5kF6WgwYtoiPoBhGVYIeA1vBW7OMw8nFduBQBi",10
        DB "HD0smREWDvqtxR1YWbTbXEER0mQCyzqgZ3zFR9uRoPGXR8c60IDZ+HJHLvHFwee4kTvM4hvJv1SO",10
        DB "FODLqAprSRgt0BOyCpkmL70mn1g4IDlRfoPfUX5mp/gQ6mVZEgt8RIeUvWOn4gr0lSnXjqfm7BGf",10
        DB "1oy9VGAqL6dsnurKKXmw3XAd+E5MpfrR50I0nvYxDtXYouK9dIOS0oAp3ahNlJzl7JBnb6v7xNGR",10
        DB "EjJUKEtRWIRLbEyrPLRD3MhMlSNiKudZDquggrxzmpSSWKUoZFZsQUE6Ok6o0aWBrEcLb3ZUw4EJ",10
        DB "ammCVdVPKMaFjqzKWSd09mdimSiYzsDWoGfwhNSJhznnlPU44yWhIbxllJzDl4nKd0svK6M5eQMh",10
        DB "I4rYsJVXmKpdzGEDnityZbmUTE4TLUJBoL1mfNAuMPMKZi4xsVEFk9I3+qd8StcGM5Fs1CDlZ8ue",10
        DB "VcsnAlWakUys0BLkYpWLMBNhLjJL5JbgZCKWQQJqrudLTijCUXSjyLZB44/S+ZSnUVBf4WdFbFeg",10
        DB "ubgC9asV8RhmTtbSVxlOvz00xpSDsjvKzZig1NwIcyfPgZFXMHKJkUuMzHIyh4ZvslHWgrlzC0sk",10
        DB "JM9HWA0Y+HS4UCLJKLx3uYYH6wps1eGmVaJbVXTrhF6FO1wZ8EehETYQRBcKKvVTQuWAVMB6daqp",10
        DB "upJFqvpF1pCBHjZwdOaD7QMfQgN01eUDSHM4fmwiR+dWEYdgMKOMNjQeeZtTd8XYXYVtKrh8w9Q1",10
        DB "ms286DTrCWUjZA6R+aPIHTjHmwJfOUnp1PusJR24dN593pKO+nTJF7l/njlMcNK131BGHhFhnUFX",10
        DB "N+RUiIdOinBIQ3Zsi97Z1b/h4EtHEhf72H+g8QyOnjKQDgbpBTrEfgYic7oNDz4DGVvCebiUNRNW",10
        DB "SiCNllUV6IpVqXqdCaDPXbaA2bKLo/90mVGkAQpm1wRCi7m9tmdOzl3U85lSUbIJVqmHAqVCOitT",10
        DB "Fl7Z2uwzk3ubfW5y1glkFxFUWh2YzoQLGbIx0APqfAxqfWDB2kTOExf6Yuqiud0tOyFuilUnxE1x",10
        DB "rRM6NUEe90DBqQcKLvZAoM4VxjORuFXI5COvxTcKb3yMq7Hp4WLEeqCIpQIWRFHB6isilH0zXmVF",10
        DB "T61C1NdcwnOGq+hk31SjkwQgNhFAiXqKIMo6JAaJAF6h7TOYRcAymDReWGddXGgZl8JQvdlauMt7",10
        DB "L472z2sT5ReqKpEZ+2JVIqfOqhLZTb9UB4hj/nIVoEx7QpBlilXUKftqCSGLFOv2cjX0Lxc9vHxx",10
        DB "SvVozWmmRVqhpsFok8Ynk8EJOa8g5wVyXiDnBXKlnKqXPZZ5oegp71kvlT0vFjFnddDlkuZiZfQ7",10
        DB "VDlRRWtFVcMVTO29BxtE+TlmfoaZS8yz8gmG+c3CCfZ4oWS6VCqR5zvw/ZZOMbUFZRtlYL0YvLk0",10
        DB "ksZcuImv+iKsu3OGajoprguK0FUc0SJdtqPifMI92lFuGI3WM2SUWPv80kSZdKtUWkTFoHpFKTaR",10
        DB "+kxIjfwYyAc7ubqZJC+7uKu6a9y8Qr3BUnK1oVO5Ib2FE18tIRLaY3mpT04LKtGUk9ulIkOyyZ45",10
        DB "mfSMZ+XGH1Vd3N11/9Dy4pWsGL7+S2XFDdUUl4qKyaQrCwvW7Flx8CTD932in92Gl3fhFnr7xMZH",10
        DB "7Y41VBJiGgemRRe6bGVwZgNitxJLvZcFSGI9YoJiXXnHa11KKAqdWuFYUPtrGuMCf/ddC6zTgsXF",10
        DB "lMWXS05tAZ9IyiJSz1dXnEuU0os7n3FDKiXInOIO83na4mh+MRdSaW4jvl9OWTKnBXmNdD3t1UjX",10
        DB "cuk56WcZb0WVGlUkj4+BKk1OUj01ygzPCjndJXKEs0yjUjl++OVjY3n6+jx5WHb2efnd+Xa3p6+5",10
        DB "o0RoiR/4y1Ro6Xbn49OPd1sCp2ne+NOHXz9oDrA6ezfddLxtHLo7Xy/e3UVCT30+X20Dfz5HsEvj",10
        DB "fNTQFHX1lX3Dz5YIBtpPDP1AVwvAUZMg/3MU+o3Pv76r7PSPaBvqtLvQmuUX/02j8e7tuz8RR83X",10
        DB "0T59vd8G2/C+2Xj3Hx8LMh8/vf33z3jRp812GCUpotaiCSLtVRi1F4dtgM6gfE8RstpBFO3b3jZJ",10
        DB "4+3ikPpt7I8dw6Q5E9p0ZjT+8+1/f/rwM0ja5sBs/Pj2M+1vWX362v/Ht399T7t9le+jQnudHyVA",10
        DB "aHbX7NUmJEBovYE5rE1IgGhot7Y1qM1IgNCsvkn/qrtIiNC65vmUgjw16A8Ylve656auQaZZaaQu",10
        DB "BH36Jk2C4SODHua0B8iCWbQCqZ/IOXFCM4BRlPiMMH3QrjRED4GFd3faENpC+AANE09bPhGLtEyD",10
        DB "nYkE7cEICEZaS8sMuZ6gNkNtQBGSCnB9t8SCs9rYhERSXjFHcNqTXDVUXd9q19oNiHUVLYMZ2RIj",10
        DB "MaojX7f6OIiS1Comp6ZC+sDH4YvQ9m4eRK5HhBeRl4O3gocqFmmmwCw0UYNJpYANBTmXyMz6b3me",10
        DB "N2mRnWhkNJaBmyTa54clGCAW53O6mpvPdRzWlcFqxKAD5y4cX0H2cbQ8Az1spSXkGwngkzcXgNSs",10
        DB "Ti/S6tv+AGGrgHDl+14NwJLUKBwS0pfZKSExzX90UZeUTER0hpunJSulYRdGzXWjmPAgxvna0D8u",10
        DB "3EONiXUU1d6hvJJv/pOe1I3TOZ1+76RAFaM2brKBGmvaoEjYoQ/mhEhz3MFYhjeN4tTOvfcREHFM",10
        DB "hOZniB/z6N75S3zwDUbY06mBSZuvO0cKOMem0VkGUSJpqoj4gR/bKGSiHgc2BOtmZad7n7SpuOzs",10
        DB "vL7OpBEuQTRegCrd3uqG0dn4mbdd+0mqG9MRMtJL20iKzaxZs4bkVZ0qbNVuAkCoAAODkBE6ivjM",10
        DB "Aie6Wm5wOJGqj4gZ3qfmbt0Swh6GzK7rFTVr7UL9Bg4uEhmhy7NysntW2NCQZuW9Snuug2jhBhS+",10
        DB "KtpTRl7SX3IlJQvy2Ehg5937T59KQaooHfk3FwyTGaacQSF2YlAjo7+k7OfHtFilnJoEqYh27p7J",10
        DB "YUFH2k+Sb5zw6pk+bpCKy4M/4XjESbFiJCaxTZgGc7kK3DUfUkKcqsWzkn8QaiHn0XuhWO0L6aNk",10
        DB "rvP+w3/9/NdPn3iqymYF5c/suNPmernkDPyLzY9k48a+J3Pyn39615zB4yQ/LQ1JPGqK0kvJFfc4",10
        DB "ygDB/2eCd8Pp9tAuIxxjgKJIjeDIzhfjxE+hIwoSl02FIE1aJoPsoyComGJVJfEKNDTkklLKDmMb",10
        DB "NYWWrlusZUQJXUYeGAGVUU2hOFqxvw/cpa9fkLfqoCXRymE7k9L6LSnPhCrZuXDULsg/+qdPM2vV",10
        DB "YsmQXYW2Q/tJVE7xdu/Hq/kyOoSIQbVtcXoun2UY+3SM0X6CuzmVceEazK9WIMNJnh28enr3rB2Q",10
        DB "30mNnE0uaIrTuEF6sU1NXrCfMHa0jCpX9IGC2JDhiurXQ9qJ3eN0FHL4xbpRMSXdwJrvcxB+lql2",10
        DB "qHcH/X4XFcRJm3WVQKuFQumr80o1Fkv9bvwgiE5uqyZldYMaET+L5q/v/6epzEGpXBmkKA61dPWi",10
        DB "OcpMjVBA+I3CAAtO5DLuUCiUxiokxorOaht6upm97RtK8RSYpBOdkJYBsr+MttoCxrwvce8KXM8P",10
        DB "SvzpSAYoZasCbIByf1Qnglqtws2UMyObrwR1KejY/QGUW8J6BfkQDMgmQB1USA0dSL12VSkIJRgX",10
        DB "eLSYiFZ8I/ECw1SohmdM18rOkqA16hPurFBkUTDSqTxDZcTRjUS/wLn1T3NeR5CUy0DANViZJYhz",10
        DB "8IW+ml73xWtvVCg1PYWcOltmUYEzU35Q4FqcvkIaDuUyV0aeziqOdnMp/H5qjnro25rBNk0DXwm2",10
        DB "uITYGw2fIV5kRNddKtCpwJd/X8J/Y9JJI0WqV6FyxrP9DflKtVcLXVVJVNzgRKx7UkBP0o1lrD8X",10
        DB "7VwqEGBMtD7cr6p88Q2tP6u0aT1PlBHtbH3vTKoT270T29UTL3Pmy+qpRMeTqu2KaGQT1ZKVuUlw",10
        DB "GFV5SXDbN1MCtSoNzYsEa6s5GhuXcQua5QLui75vjV7tm16/1nZuJs9iQcb4jk0rqeLUdJWZ4fL6",10
        DB "irtxR1Y4W+WMDU7GsgbfcN5a831+UG+eEzk3eSW1UymlyH3LMVX2LLZ70RH7Fwobmb/tF10UGV5y",10
        DB "jBOiWwM4jmn8Jt/fxazQrD+AX+v2WSj4bUbXzyJF5aRzWaP+knfNUdSuBkehEdCuh1bjGwoog9vv",10
        DB "KvZQiX1XpoD/v9hxreY7pN8ttgT2RoM6cD8djAAJUaQNLmqGw3BFzmeFQ/3G5TvrwVW9Hvx9FF5Q",10
        DB "qBE4QyuoxUmlbVCXQ88vhi7cDF24Gip3rlArKooqTcDKO8k68dbF4pUVdSqIIRZf+yU+qtKi8pXl",10
        DB "a3FHeS+voo/xNuVCqdiKnposf6f3qGUkmTTZUylNSZJIEUZxDZsu1z70ncY6NUEuikpMchaeEvqM",10
        DB "YP1nsNPqpFhdXsx3/vLu89v3v7796WehufL+cofYyW1gFHjlzYDqKyXoMjt0xd/BDmhY+P1Sv1gl",10
        DB "Sbb6/LCks5Z0qndqBCBlJh3ZgpAvrtwgoG8rpAcobqSWwygFAa/oleFKBbKqa6QP+cu0Ix866ki6",10
        DB "jJe/lDChj3KDdvW+zjBUzcmVOzaKy/ZYmYlu8NWJq/P4rNyVTsDXa3Rhb94OirKbCHtnBTtFmoTL",10
        DB "4FNvmnS4yfKKdYAWgQvqKhpHOktFsVVMK2ZLuOS4wnC13Ubv0jFrZKgf4K8q+IhL4ZKzq1MZWkuS",10
        DB "fDsky/g7bT1qPFcQ2ji85+pKhDxjm7AqymuP73VcrKU/8tXmc/o+aT6ncNScz8mR5/MmSEmX5u+w",10
        DB "/g93fvqb",10
        DB "EOF",10
        DB "python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write(zlib.decompress(base64.b64decod"
        DB "e(sys.stdin.read())))' < /tmp/s.z | sh",10,0
; @@SVC-END@@
PIB_SvcEnd:
