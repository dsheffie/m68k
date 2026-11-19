; expect: uncached access in a flow (millicode assist)
; args: --crack 2
; pin: --crack
; An uncached guest load that is the SECOND uop of its instruction (CRACK_LD:
; rd = rs1 + imm; rd = load (rd)) makes no access: it traps the instruction
; (uop.vh in_flow, exec.sv GFAULT_FLOW, UISA_TT_GFLOW).  First a loop of
; one-uop device reads -- a load to x0 is not cracked -- under data-dependent
; branches, each at the non-speculative point as ever, then COUNT (a hidden
; load: cracked, but its flow's first uop, so it never traps) checks them.
; The cracked guest load of TICK stops the run, with no bus read: top.cc's
; device compare (RTL vs ISS) at the end.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, CM 10 (noncachable serialized)
        csrw dtt0, x1
        li x9, 0x50f00000
        li x1, 0x2545f491
        addi x3, x0, 0
        addi x4, x0, 100
        addi x20, x0, 0
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        b.eq x7, x0, L2
        ld.32.gd x0, 0(x9)            ; TICK, one uop
        addi x20, x20, 1
L2:     addi x3, x3, 1
        b.ne x3, x4, L
        ld.32.h x11, 4(x9)            ; COUNT (hidden: no trap)
        b.ne x11, x20, fail
        ld.32.gd x12, 0(x9)           ; TICK, uop 2 of a flow: the trap
        halt 2
fail:   halt 1
