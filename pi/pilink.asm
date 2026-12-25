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
        DB "eNq1WnuT2kiS/59PIcfFNFJTYEk8G1A7PH7cTpxvZmO8e3sXBEsIJEDbIGFJNNLZ/u73y6ySkGja",10
        DB "472dsbtRKSsrK1+Vj6JXbqrday/T/eFl6sexG4SdlTadNt/98r7ZSPOD7/lr7RgmwSb0PW21dWPt",10
        DB "OJqUM1V4UoGXK5JtFKfa0RpU1jAoqYJK9CAEcteeNP4N4CD0tb/99LNmm2b5/usvf/uo2YPy/c0v",10
        DB "H/BuNZLUTYOVtorChLfTPP+QbpMZ4c+dz7boiYEYCcsUli2snrAGwhoJuye6mLJFfyCGtrgD0B6I",10
        DB "hjUYCNs2MQ2UkSm6wO4CpWcCuQ9skOkPB18nF9uOtE9HN4YeZ4M+NgUB0RV93vhOWFZl66Gw7gTt",10
        DB "YAu7S2xgW3so7DvR6JrEU7crumAO+w5FdyS6d6JnEaO9ruj1wITogZ2hAIO9O9EHO5YgxrBdT/T7",10
        DB "JA9+Gv2h6I9E/45+Bib/WPxjFz/d4qd38fNEOOg0Sf1DMrOHkM1Ssg1JMptkImkgyohZvyPmwAe2",10
        DB "gF5HlrizoVazCy1AeohoQQQLnFhDUgW0YI7OOyYjOFa4SGd2fzAvoVDvzg29CyDYOgXhDH5yi9/z",10
        DB "BHlS7LteXkNd7h5m3cF81jPvqkS6trbMEpoRy1w+t+6jT4P6cm/Wu7rYyzAhll4uH1s8ruhv6Smv",10
        DB "tEyoEGqG4BaMbY3gZwNoDr7W75liOCBPBdDqVdVSetnS2wWbbaroQHn8v8//B/T/a00N+yCOo7jG",10
        DB "cJKZIsnNEvYYBXT4glSnkfG5QesC8TBprKNYDxxzEkwtezQJWi01+egEU2fQe1V4fDAfF0MgtgOS",10
        DB "n20YzB09GRmP5XsL8xKmtx+NSeNrZQ/YtrZHdyA5eMDsw9QeTh4w2QjWenDvSG98mBuPLQehh32D",10
        DB "NjvyZl8bbH3HoiGUfwsv8aKTki/202MckudMvjZY+CQP020hPakoE7ncO8fe+RTONclpcwJlAGUM",10
        DB "yphZwt86iFNmS9ez2363ld/ad8YPd0PjtmsR7O+5cdO1jFtrOGHsFSiQHMAm5L7xg2Va056xIob9",10
        DB "XeJrPNmyb3Pjh9HdtIsZ+zyzndpd0wSsO2mQ++fk/K2MpLcGhr79oq+mU6tnsHq/sjIPx1SXji74",10
        DB "kfMjWq9F4Ve3HoN2fqhESkQgbg8ZfnP8bsE5cJKUGV/mN2Y2gsTAxdgxs+H79+9hZIemIKnd0pcZ",10
        DB "BpMGlpBVbg0cn2Q+OWSOdkMnhsY5j3Meb3m8pXHjK0n6WVL7YWDcDogaBlVqOMslOZzeklyelOT4",10
        DB "FDM94hnCOg4YhkzOMptALGeZ47GFMRiBMMDyly86lMADAFoY348QpL580bDyBZbyKMcoZ4wXDl63",10
        DB "UIQk1VDeZdV9G2TYtyHAjMjCV8lhJ7xK7VOuNSdnsy0S362brrDPpXZEUD2wFKd4R6kpOhxm9gYm",10
        DB "mzSkvkgJDakuUkRDacshYeucVGLg/hTFHrNzkuycCnaWmXPK7u8HiKHOKafBFfOR88ptXjhSqZIX",10
        DB "qVbJDCnWKLZXHKtXJYp+ym8GXdDttfRTRsP5BZsbPz3ppMBM0CfxiK1lKCQnOEeA8vCUm0gRESNb",10
        DB "JKeRUaiUw9y42IYD+mJ/3NHB07bubs3buUole4eX6e7UfNV2xy6WE95BnVP8o2ladrs3cKBwhN4b",10
        DB "9/d9o+SFVkpks30wxofK/hy30miRuPvDzmcGHmn324Q/11Lkx/Kc3iZwi9s1PiRt+DxAjzAUm+U2",10
        DB "uXesuzvGw/MSc+2AFBQ9ndoXOtj58YF3dwVnOf6k3VlBStRlm4Qn3YT+xvHu762+1EXMmwNoFKhm",10
        DB "2yP5Sx0BeWRAnBaNb+x+n14IZpRL43JpXKpOQtxWXLUZMcDJc7HzH31ptSLfVRijV8ovz/AGoDe1",10
        DB "zNKLbEqkPqzqtQGdIhEYr6zx+QyBwiu7TShjuyXp1jSYrNydv9jErscMbVAkEQenCmOmWDonmTs2",10
        DB "DiFI3k5TGHbpaO3TBFh/R/bgQLYpjb4pGd8YNRR9Qyq8d2xj4/QtxCqwD6DU75J0LTEoli9hdaj7",10
        DB "7KCDmmgV/+ThpXib3dFfJLvoIJ10a5rsIltLPU1LiuvLB6Wfqgkr2lHpzTLbIGKIk2+0ns6alpoN",10
        DB "jUvTA3e1SFax74eLXDLjkzeI8izzaOXuF3KEXiX43yhUhvACZBCKKgZjtHmoKLjL6NEnM1HdQGYK",10
        DB "j3vh+aH4pFI9LSZrnYnIle0zwYkkoixEiDiSXZSCBi+iIeoHEJZhhYC38Fbs4jDzcF65FQCIcfSw",10
        DB "ZEZYOui3lvdgZdlucwVFSNMpLOuAnvEZH21HgiafvjjWkQbMxqd7colPDj4njdxhFl9J/qVypACf",10
        DB "xlVYS8JogZ6QVcg0eek1+dTCAcmJ8iv8jvMLO8XHUC/LkljgIzqm7B17FVegr0y5djwz51/wac3Z",10
        DB "SwWm8nLK5qmunJIH2w03O9+JqVQ/+VyIxrM+xqEaW1S8l25QUhowpaHaRMlZzo549q66TxydKCFD",10
        DB "hbIUhUW4xMa0ykN7xI3MVDkipnKe5bAKKsg750kpiVWKQmbFFhSko9OUGl0ayHq08GZHNRyYoJZm",10
        DB "t676CcW40JFVOeuEzv5crBIF0xnYGvQMnpA68TDnnLMeZ7wkNIS3ipJL+CpR+W7lZWU0J28gZEQR",10
        DB "G7byClO1izlswHNFriyXkslpokUoCLS3jA/aBWZewcwlJjaqYFL6Rv+Uz+jaYC6SrRqk/GzZ82r5",10
        DB "RKBKM5KJNVqCXKxzEWYizEVmidwSnEzEapeAmuv5khOKcBTdKLJt0fijdD7naRTUN/hZE9sVaC5u",10
        DB "QP1mTTyGmZO19HWG02+PjAnloOyecjMmKDU3wtzJc2DkFYxcYuQSI7OczKHhq2yctWDu3MISCcnz",10
        DB "MVYDBj4dLpRIMgrvXa7hwboCW3W4aZXoVhXdOqNX4Q5XBvxRaIQNBNGFgkr9lFA5IBWwXp1qqq5k",10
        DB "kap+kTVkoIcNHJ35YPvAh9AA3XT5ANIcjh+byNG5VcQhGMwpo42ML7zNubti7K7CNhVcvmHqFs1m",10
        DB "XnSa9YSyFTKHyPxR5A6c422Br5ykdOpD1pIOXDrvIW9JR/16zRe5f547THDatV9RRh4TYZ1BN0Ny",10
        DB "KsRDJ0U4pCE7tkXv7OrfcPCVI4mLQ+w/0ngOR08ZSAeD9AIdYj8DkTkNwqPPQMaWcB6uZM2ElRJI",10
        DB "o1VVBbpiVapeZwLoc1ctYLbs4uh/vc4o0gAFs1sCocUMbu25k3MX9XSmVJRsglXqoUCpkC7KlKVX",10
        DB "tjaHzOTe5pCbnHV2sovYVVodmM6ECxmyMdB31PkY1PrAgrWJnCeu9MXURXO7W3ZC3BSrToib4lon",10
        DB "dG6CPO6BduceaHe1BwJ1rjCeiMStQiYfeS2+UXjjY1yNTY9XI9YjRSwVsCCKClafEaHs4WSdFT21",10
        DB "ClGfcwnPGa6ikz2sRicJQGwigBL1HEGUdUgMEgG8QtsXMIuAZTBpPLPOurrQMq6FoXqztXRXD14c",10
        DB "HZ7WJsovVFUiM/bVqkROXVQlspt+rg4Qp/z5KkCZ9owgyxSrqFMO1RJCFinW3fVq6F8uenj58pzq",10
        DB "0ZrTTIu0Qk2D0SaNT6eDM3JeQc4L5LxAzgvkSjlVL3ss80rRU96zXit7ni1iLuqg6yXN1crod6hy",10
        DB "oorWiqqGK5jaew82iPJLzPwCM5eYF+UTDPObhRPs8UzJdK1UIs934PstnWJqC8o2ysB6NXhzaSSN",10
        DB "uXQTX/VFWHfvjNR0UlwXFKGrOKJFumxHxfmEe7Sj3DAarSfIKLEO+bWJMulWqbSIikH1ilJsIvWZ",10
        DB "kBr5MZAPdnJ1M0lednVXdde4fYF6g6XkakOnckN6Cye+WkIktC/lpT45LahEM05u14oMySZ75nTa",10
        DB "M56UG39UdXF/3/1Dy4sXsmL4/C+VFUOqKa4VFdNpVxYWrNmL4uCrDN8PiX5xG17ehVvo7RMbH7U7",10
        DB "1lBJiGkcmBZd6LKVwZkNiN1KLPVeFiCJ9QUTFOvKO17rWkJR6NQKx4LaX9OYFPj771pgnRcsr6Ys",10
        DB "vlxyagv4RFIWkXq+ueFcopRe3PlMGmUm5IXnOzeOBJZpVCqsd7+8b6zOXzMnj6vOIS+/Yw72B/o6",10
        DB "OEqElvg7f5UKLQ32Pj79eB8QOE3zxp/e/fpOc4DVObjptuMFcejufb14d5cJPfXFYh3s/MUCQSGN",10
        DB "83FDU9TVV9sNP1vh0Gg/MfQdteDAUZMg/3MU+o2Pv76p7PSPKAh12l1ozfIL8qbRePP6zZ+Io+bL",10
        DB "6JC+PAS7IHxoNt78x/uCzPsPr//9I170WbMdRkmK071sgkh7HUbt5THYoYIu31Mc7fYuig5tL0jS",10
        DB "OFgeU7+N/bFjmDTnQpvNjcZ/vv7vD+9+BknbHJiNH19/pP0tq09fj//4+q9vabfP8n1caK/zowQI",10
        DB "ze6avdqEBAitNzBHtQkJEA3tzrYGtRkJEJrVN+lfdRcJEVrXvJxSkK8N+qJ/9aB7buoaZJq1RupC",10
        DB "cKRvnCQYPjLoYU57hCyYRcmc+omcE2c0AxhFKcwIs0ftRsMpE1h4f6+NoC0cM9Aw8bTlE2dWyzTY",10
        DB "mUjQHoyAQ6u1tMyQ6wlqM9QGFEe3ANd3Syw4q41NSCTlFQsc4gPJVUPV9UC71YYg1lW0DGYkIEZi",10
        DB "VBG+bvUtVAFMah2TU1PBeeTj8EloBzffRa5HhJeRl4O3gocqFmmmwCw0UYNJpYANBbmUyMz6r3me",10
        DB "N2mRnWhkoKl2k0T7+LgCA8TiYkFXWIuFjsO6NliNGHTg3IXjK8ghjlYXoMdAWkK+kQA+eXMBSM3q",10
        DB "9DKtvh2OELYKCNe+79UALEmNwjEhfZmdEhLT/HsX+btkIqIz3DwvWSsNuzBqrhvFhAcxLteG/mnp",10
        DB "HmtMbKKo9g7llXzzn76kbpwu6PR7ZwWqGLV1ky3UWNMGRcIOfTAnRJrjDsYyvGkUp/bug4+AiGMi",10
        DB "ND9D/FhED85f4qNvMMKBTg1M2nzZOVHAOTWNzmoXJZKmiojv+BFEIRP1OLAhWDcrOz34pE3FZWfv",10
        DB "9XUmjXAJovESVOmWUzeMztbPvGDjJ6luzMZoWJ7bRlJsZs2aNSSv6lRhq3YTAEIFGBiEjNBRxGcW",10
        DB "ONHVcoPDiVR9RMzwPjV365YQ9jBkQF2vqFlrF+o3cHCRyAhdnpWz3bPChoY0K+9V2nOzi5bujsJX",10
        DB "RXvKyCv6i6ekZEEeGwnsvHn74UMpSBWlI/82gWEyw5QzKFjODGpk9OeU/fSYFquUU5MgFdEu3TM5",10
        DB "LulI+0nyjRNePdOnLVJxefCnHI84KVaMxCSChGkwl+udu+FDSogztXhe8g9CLeQ8ei8Uq30ifZTM",10
        DB "dd6++6+f//rhA09V2ayg/Jkdd9bcrFacgX+x+ZFs3dj3ZE7+809vmnN4nOSnpSGJR01Reim54gFH",10
        DB "GSD4/1zwbjjdHtpKhGMMUBSpERzZ+WSc+Sl0REHiuqkQpEnLZJBDtNtVTLGukngBGhpySSllh7GN",10
        DB "mkJL1y3WMqKEriIPjIDKuKZQHK3YP+zcla9fkbfqoCXRymG7kNL6LSkvhCrZuXLUrsg//qdPM2vV",10
        DB "YsmQXYW2R5tGVM7x9uDH68UqOoaIQbVtcXqun2UY+3yM0aaBuwWVceEGzK/XIMNJnh28enoPrB2Q",10
        DB "30uNXEwuaYrTuEF6sU1NXkSfMfa0jCpX9EuC2JDhiurXY9qJ3dNsHHL4xbpxMSXdwFocchB+kqn2",10
        DB "qHcH/X4XFcRZm3WVQKuFQukr5ko1Fkv9bv3dLjq7rZqU1Q1qRPwsm7++/Z+mMgelcmWQojjU0vWz",10
        DB "5igzNUIB4TcKAyw5kcu4Q6FQGquQGCs66yD0dDN73TeU4ikwSSc6I612yP4y2mpLGPOhxL0vcD1/",10
        DB "V+LPxjJAKVsVYAOU++M6EdRqFW5mnBnZfCWoS0HH7g+g3BLWK8iHYEA2AeqgQmroQOq1q0pBKMG4",10
        DB "wqPFRLTi5v4ZhqlQDS+YrpWdJUFr3CfceaHIomCkU3mByojjoUS/wrn1T3NeR5CUy0DANViZJYhz",10
        DB "8DUzGeFQvPbGhVLTc8ips2UWFTgz5e8KXIvTV0jDkVzmysjTWcfRfiGFP8zMcQ99W3MXpOnOV4It",10
        DB "ryH2xqMniFcZ0XWXCnQq8OXfYfDfYnTSSJHqVahc8Gx/Q75S7dVCV1USFTc4E+ueFdCTdGMZ6y9F",10
        DB "u5QKBBgTrQ/3qypffEPrTyptWs8TZUS7WN+7kOrMdu/MdvXEy5z5vHoq0fGsarsiGtlEtWRlbhIc",10
        DB "RlVeEtz2zZVArUpD8yzB2mqOxsZ13IJmuYD7ou9bo1f7ppcvtb2bybNYkDG+Y9NKqjg3XWVmuL6+",10
        DB "4m7ckRXOVjljg7OxrME3nLfWfF8e1OFTIpcmr6R2KqUUuW85psqexXbPOmL/SmEj87f9rIsiw0uO",10
        DB "cUJ0awDHMY3f5Pu7mBWa9Qfwa909CQW/zejmSaSonHQua9RfvG44itrV4Cg0Atr10Gp8QwFlcPtd",10
        DB "xR4pse/LFPD/Fzuu1XzH9LvFlsDeeFAHHmaDMSAhirTBVc1wGK7I+aRwqN+4fGc9uK7Xg7+PwgsK",10
        DB "NQIXaAW1OKm0Depy6OnF0JWboStXQ+XOFWpFRVGlCVh5J1kn3rpavLKizgUxxOJrv8RHVVpUvrJ8",10
        DB "Le4oH+RV9CkOUi6Uiq3oqcnyd/aAWkaSSZMDldKUJIkUYRTXsOlq40PfaaxTE+SiqMQkZ+EZoc8J",10
        DB "1n8CO69OitXlxXznL28+vn776+uffhaaK+8v94id3AZGO6+8GVB9pQRdZ4eu+DvYAQ0Lv1/rF6sk",10
        DB "yVYfH1d01pJO9U6NAKTMpCNbEPLFtbvb0bcV0gMUN1LLYZSCgFf0ynClAlnVNdKH/FXakQ8ddSRd",10
        DB "xstfSpjQR7lBu3pfZxiq5uTKHRvFZXuszEQ3+OrE1Xl8Uu5KJ+DrNbqwN+8GRdlNhL2Lgp0iTcJl",10
        DB "8Lk3TTrcZHnFOkCLwAV1FY0jnaWi2CqmFbMlXHJcYbjabqN36Zg1MtQP8FcVfMSlcMnF1akMrSVJ",10
        DB "vh2SZfy9thk3nioIbRzec3UlQp4RJKyK8trjex0Xa+mPYbXFgr5PWiwoHDUXC3LkxaIJUtKl+Tus",10
        DB "/wN/hMHa",10
        DB "EOF",10
        DB "python3 -c 'import sys,base64,zlib;sys.stdout.buffer.write(zlib.decompress(base64.b64decod"
        DB "e(sys.stdin.read())))' < /tmp/s.z | sh",10,0
; @@SVC-END@@
PIB_SvcEnd:
