; expect: uncached access in a flow (millicode assist)
; args: --crack 32
; pin: --crack
; A cas flow (CRACK_CASEA: tmp = rs1 + imm; [tmp = tmp + 0;] cas (tmp), the
; PLA's shape, serialized) whose cas translates uncached traps (uop.vh
; in_flow) even though the flow runs alone and non-speculatively: no atomic
; reaches the test device (top.cc fails any atomic access to it).  The cas is
; uop 3 here (imm[2] clear); the TICK reads before it must survive.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, CM 10
        csrw dtt0, x1
        li x9, 0x50f00000
        ld.32.gd x10, 0(x9)           ; TICK = 1
        addi x11, x0, 7
        cas.32.gd x11, x10, 0(x9)     ; the trap
        halt 1
