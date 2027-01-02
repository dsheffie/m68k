; expect: misaligned access
; args: --crack-pre 3 --crack-post 4
; pin: --crack --crack-pre --crack-post
; A fault in uop 4 of an 8-uop flow (fe_uisa.sv long flows: 3 pads, the
; load, 4 pads): after long flows that commit (and a loop of them under
; data-dependent branches), a misaligned guest load faults.  The whole
; instruction is discarded -- none of its uops retires, rd keeps its value
; (top.cc checks the registers at the stop, and that no part of the
; instruction committed) -- and the run stops at its pc.
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 100
        addi x20, x0, 0
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0x3fc
        add x2, x2, x9
        st.32.gd x1, 0(x2)
        ld.32.gd x8, 0(x2)
        andi x7, x1, 1
        b.eq x7, x0, L2
        ld.16s.gd x10, 2(x2)
        xor x20, x20, x10
L2:     add x20, x20, x8
        addi x3, x3, 1
        b.ne x3, x4, L
        li x8, 0x12345678             ; must survive
        andi x2, x1, 0x3fc
        add x2, x2, x9
        ld.32.h x8, 2(x2)             ; misaligned: uop 4 faults
        addi x8, x8, 1                ; not reached
        gexit
