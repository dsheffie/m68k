; branch prediction: jal x1 / jalr x1 / jalr x0, x1 as calls and returns (they
; share the l1i's return stack with call / ret, but don't move the millicode
; return stack): two call sites of one function, recursion deeper than the
; stack, indirect calls, and call / ret between them
_start:
        li x2, 0x22000             ; a memory stack
        addi x20, x0, 0
        addi x21, x0, 0               ; i
        addi x22, x0, 300
Lloop:  addi x10, x21, 3
        jal x1, twice
        add x20, x20, x10
        jal x1, leaf                  ; a second call site
        xor x20, x20, x10
        andi x5, x21, 1
        la x6, leaf
        b.eq x5, x0, Lind
        la x6, twice
Lind:   jalr x1, x6, 0                ; computed, two targets
        sub x20, x20, x10
        andi x5, x21, 15
        b.ne x5, x0, Lskip
        addi x10, x0, 12
        jal x1, deep
        add x20, x20, x10
Lskip:  addi x21, x21, 1
        b.ne x21, x22, Lloop
        call ua                       ; the millicode stack is still empty: 4 deep
        add d0, x20, x0
        gexit
leaf:   slli x11, x10, 2
        xori x10, x11, 0x2d
        jalr x0, x1, 0
twice:  addi x2, x2, -8
        st.32.h x1, 4(x2)
        jal x1, leaf
        call ua
        jal x1, leaf
        ld.32.h x1, 4(x2)
        addi x2, x2, 8
        jalr x0, x1, 0
deep:   b.eq x10, x0, Lret
        addi x2, x2, -8
        st.32.h x1, 4(x2)
        addi x10, x10, -1
        jal x1, deep
        addi x10, x10, 5
        ld.32.h x1, 4(x2)
        addi x2, x2, 8
Lret:   jalr x0, x1, 0
ua:     addi x10, x10, 7
        call ub
        ret
ub:     xori x10, x10, 0x33
        call uc
        ret
uc:     call ud
        ret
ud:     addi x10, x10, 1
        ret
