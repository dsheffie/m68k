; Wrong-path probe sequences must not reach the side-effect test device: a
; data-dependent branch (mispredicted about half the time) skips a probe +
; ld.c pair that reads TICK and FIFO.  When the branch is taken but predicted
; not, the pair runs down the wrong path with u true; its uncached reads wait
; for the ROB head and are squashed.  COUNT (read through hidden space, no side
; effect) must equal the reads the program made, and TICK / FIFO values the
; architectural counts; top.cc also compares the RTL's device with the ISS's.
; A second pair is skipped by a branch on u itself (b.nu) after a failing probe.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, S either, CM 10 (noncachable)
        csrw dtt0, x1
        li x1, 0x0100c004             ; DTT1: 0x01, S either, W
        csrw dtt1, x1
        li x9, 0x50f00000
        li x3, 0x01000000
        li x25, 0xf1f00000
        li x1, 0x2545f491
        addi x5, x0, 0
        addi x4, x0, 300
        addi x20, x0, 0               ; side-effecting reads
        addi x21, x0, 0               ; TICK reads
        addi x22, x0, 0               ; FIFO pops
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        b.ne x7, x0, S1               ; skip the pair
        probe.r.us.gd x0, 0(x9)
        ld.c.32.gd x10, 0(x9)         ; TICK
        addi x21, x21, 1
        addi x20, x20, 1
        b.ne x10, x21, fail
S1:     andi x7, x1, 2
        add x8, x9, x0
        b.eq x7, x0, P2
        add x8, x3, x0
P2:     probe.w.us.gd x0, 8(x8)       ; device: ok; the W region: fails
        b.nu S2
        probe.r.ua.gd x0, 8(x9)
        ld.c.32.gd x11, 8(x9)         ; FIFO
        add x12, x25, x22
        b.ne x11, x12, fail
        addi x22, x22, 1
        addi x20, x20, 1
S2:     ld.32.h x13, 4(x9)            ; COUNT
        b.ne x13, x20, fail
        addi x5, x5, 1
        b.ne x5, x4, L
        gexit
fail:   halt 1
