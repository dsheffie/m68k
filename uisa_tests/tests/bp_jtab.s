; branch prediction: indirect jumps -- a jalr through a table of handler
; addresses in memory on a repeating 0,1,2,..,5 pattern, a bx dispatch on
; i mod 4, and a monomorphic jalr (BTB indirect entries, ITT)
_start:
        li x2, 0x40000                ; the table
        la x3, H0
        st.32.h x3, 0(x2)
        la x3, H1
        st.32.h x3, 4(x2)
        la x3, H2
        st.32.h x3, 8(x2)
        la x3, H3
        st.32.h x3, 12(x2)
        la x3, H4
        st.32.h x3, 16(x2)
        la x3, H5
        st.32.h x3, 20(x2)
        la x9, Lmono
        addi x20, x0, 0
        addi x1, x0, 0                ; i
        addi x4, x0, 0                ; i mod 6
        addi x5, x0, 6
        li x6, 600
Lloop:  slli x7, x4, 2
        add x7, x2, x7
        ld.32.h x8, 0(x7)
        jalr x0, x8, 0                ; polymorphic, history-correlated
H0:     addi x20, x20, 1
        jal x0, Ldisp
H1:     addi x20, x20, 2
        jal x0, Ldisp
H2:     slli x20, x20, 1
        jal x0, Ldisp
H3:     xori x20, x20, 0x77
        jal x0, Ldisp
H4:     addi x20, x20, -5
        jal x0, Ldisp
H5:     add x20, x20, x1
Ldisp:  andi x10, x1, 3
        bx x10, 0, 2
        jal x0, B0
        jal x0, B1
        jal x0, B2
        jal x0, B3
B0:     addi x20, x20, 10
        jal x0, Lm
B1:     xori x20, x20, 0x100
        jal x0, Lm
B2:     sub x20, x20, x1
        jal x0, Lm
B3:     addi x20, x20, 3
Lm:     jalr x0, x9, 0                ; monomorphic
        addi x20, x0, -1              ; skipped
Lmono:  addi x4, x4, 1
        b.ne x4, x5, Lnw
        addi x4, x0, 0
Lnw:    addi x1, x1, 1
        b.ne x1, x6, Lloop
        add d0, x20, x0
        gexit
