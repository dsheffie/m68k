; pin: --crack
; (crack pinned to 0: these are one-uop uncached guest loads -- cracked, each
; would be a flow and trap, uop.vh in_flow; testdev_crack.s is the cracked
; hidden-space version, icq_flow_unc_*.s the traps)
; the side-effect test device (uisa_iss.hh testdev, 0x50f00000): noncachable
; loads reach the bus exactly once each.  DTT0 maps 0x50 noncachable serialized
; (CM 10); TICK (+0) and FIFO (+8) are read under data-dependent branches (half
; of them mispredicted), through .gd (CM 10), .gp (ITT0, CM 11: noncachable)
; and hidden space (outside RAM: uncached), whole words and halves.  After each
; iteration COUNT (+4, no side effect) must equal the reads the program made;
; top.cc also compares the RTL's device with the ISS's at the end.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, S either, CM 10
        csrw dtt0, x1
        li x1, 0x5000c060             ; ITT0: 0x50, S either, CM 11
        csrw itt0, x1
        li x9, 0x50f00000
        li x25, 0xf1f00000            ; FIFO's first value
        li x1, 0x2545f491
        addi x3, x0, 0
        addi x4, x0, 200
        addi x20, x0, 0               ; side-effecting reads so far
        addi x21, x0, 0               ; TICK reads so far
        addi x22, x0, 0               ; FIFO pops so far
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 3
        b.eq x7, x0, A
        andi x8, x1, 4
        b.ne x8, x0, B
        ld.32.h x10, 8(x9)            ; FIFO, hidden
        add x11, x25, x22
        b.ne x10, x11, fail
        addi x22, x22, 1
        addi x20, x20, 1
        jal x0, C
A:      ld.32.gd x10, 0(x9)           ; TICK, CM 10
        addi x21, x21, 1
        addi x20, x20, 1
        b.ne x10, x21, fail
        andi x8, x1, 8
        b.eq x8, x0, C
        ld.32.gp x10, 8(x9)           ; FIFO, CM 11
        add x11, x25, x22
        b.ne x10, x11, fail
        addi x22, x22, 1
        addi x20, x20, 1
        jal x0, C
B:      ld.16u.gd x10, 2(x9)          ; TICK's low half
        addi x21, x21, 1
        addi x20, x20, 1
        zext16 x12, x21
        b.ne x10, x12, fail
C:      ld.32.gd x13, 4(x9)           ; COUNT
        b.ne x13, x20, fail
        ld.32.h x14, 12(x9)           ; ID: no side effect
        addi x3, x3, 1
        b.ne x3, x4, L
        st.32.gd x0, 12(x9)           ; reset (a device store, after retirement)
        ld.32.gd x15, 4(x9)           ; 0
        b.ne x15, x0, fail
        ld.32.gd x16, 0(x9)           ; 1
        gexit
fail:   halt 1
