; native code's guest accesses at any alignment: in a line, across two lines,
; across 4 KB with translation off; store to load through every offset
_start:
        li x1, 0x20ff0                ; the last line before a 4 KB boundary
        li x2, 0x8091a2b3
        li x3, 0xc4d5
        addi x20, x0, 0
        addi x21, x0, 0
        addi x22, x0, 24
Lloop:  add x4, x1, x21
        st.32.gd x2, 0(x4)
        ld.32.gd x5, 0(x4)
        add x20, x20, x5
        b.ne x5, x2, Lbad
        st.16.gd x3, 1(x4)
        ld.16u.gd x6, 1(x4)
        b.ne x6, x3, Lbad
        ld.32.gd x7, 1(x4)
        xor x20, x20, x7
        ld.16s.gd x8, 3(x4)
        add x20, x20, x8
        ld.8u.gd x9, 2(x4)
        add x20, x20, x9
        slli x10, x20, 1
        srli x11, x20, 31
        or x20, x10, x11
        addi x2, x2, 0x123
        addi x21, x21, 1
        b.ne x21, x22, Lloop
        add d0, x20, x0
        gexit
Lbad:   halt 1
