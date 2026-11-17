; a 3000-iteration loop driven by a xorshift generator: data-dependent
; branches and bx dispatch, loads and stores into a 1KB buffer (every size),
; multiplies and divides, calls, rdg/wrg and CSRs, mixed so the out-of-order
; core has dependent and independent work in flight across mispredicts
_start:
        li x1, 0x2545f491             ; generator state
        li x2, 0x40000                ; buffer
        addi x3, x0, 0                ; iteration
        li x4, 3000
        addi x20, x0, 0               ; checksum
Lloop:  ; xorshift32
        slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        ; a word slot and a byte slot in the buffer
        andi x6, x1, 0x3fc
        add x7, x2, x6
        ld.32.h x8, 0(x7)
        add x8, x8, x1
        st.32.gd x8, 0(x7)
        srli x9, x1, 7
        andi x9, x9, 0x3ff
        add x9, x2, x9
        st.8.h x1, 0(x9)
        ld.8s.gp x10, 0(x9)
        add x20, x20, x10
        ; dispatch on three bits
        bx x1, 20, 3
        jal x0, C0
        jal x0, C1
        jal x0, C2
        jal x0, C3
        jal x0, C4
        jal x0, C5
        jal x0, C6
        jal x0, C7
C0:     mul x11, x1, x8
        mulh x12, x1, x8
        add x20, x20, x11
        xor x20, x20, x12
        jal x0, Lnext
C1:     divu x11, x8, x1
        rem x12, x1, x3
        add x20, x20, x11
        sub x20, x20, x12
        jal x0, Lnext
C2:     call fn
        add x20, x20, x13
        jal x0, Lnext
C3:     andi x14, x1, 15              ; rdg/wrg reach only the guest registers 0-17
        wrg x14, x20
        andi x15, x3, 15
        rdg x15, x15
        xor x20, x20, x15
        jal x0, Lnext
C4:     csrr x16, scratch_base
        add x16, x16, x1
        csrw scratch_base, x16
        add x20, x20, x16
        jal x0, Lnext
C5:     ld.16s.h x17, 2(x7)
        st.16.ga x20, 0(x7)
        bfinsi x20, x17, 8, 12
        jal x0, Lnext
C6:     b.lt x1, x0, Lneg
        clz x18, x1
        add x20, x20, x18
        jal x0, Lnext
Lneg:   cpop x18, x1
        sub x20, x20, x18
        jal x0, Lnext
C7:     bfffo x19, x1, x8
        sh3add x20, x20, x19
Lnext:  addi x3, x3, 1
        b.ne x3, x4, Lloop
        add d0, x20, x0
        gexit
fn:     mul x13, x1, x1
        call fn2
        ret
fn2:    xor x13, x13, x3
        b.geu x13, x1, Lfn2
        addi x13, x13, 1
Lfn2:   ret
