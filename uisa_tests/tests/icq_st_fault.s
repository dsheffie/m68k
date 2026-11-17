; expect: misaligned access
; args: --crack 4
; the ICQ (core.sv) with CRACK_ST (decode_uisa.sv): a plain store is
; tmp = rs1 + imm; store (tmp).  A misaligned store faults on its second uop
; after the first completed: nothing is stored (top.cc compares all of memory
; at the stop).  Before it, a loop of cracked stores and loads.
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 300
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0x3fc
        add x2, x2, x9
        st.32.h x1, 0(x2)
        st.16.gd x3, 2(x2)
        st.8.gp x1, 1(x2)
        ld.32.h x8, 0(x2)
        andi x7, x8, 1
        b.eq x7, x0, L2
        st.32.h x8, 4(x2)
L2:     addi x3, x3, 1
        b.ne x3, x4, L
        andi x2, x1, 0x3fc
        add x2, x2, x9
        li x5, 0xdeadbeef
        st.32.h x5, 1(x2)
        gexit
