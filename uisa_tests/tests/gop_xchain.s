; multi-precision carry / X chains: 256-bit add, subtract and negate with
; addx / subx / negx (X carries, Z sticky across the words), 160-bit rotates
; through X, and packed-BCD strings with abcd / sbcd / nbcd, a byte at a time
; from memory; .nf ops interleaved (they read X but leave it), and the result
; flags read back with rdccr at each step.  Repeated over xorshift operands.
_start:
        li x1, 0x2545f491             ; generator
        li x2, 0x40000                ; BCD buffers
        addi x3, x0, 60               ; iterations
        addi x31, x0, 0
Lit:    ; eight random words: a = x10..x13, b = x14..x17
        slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        add x10, x1, x0
        mul x11, x1, x1
        xor x12, x1, x11
        sub x13, x0, x1
        rol x14, x1, x3
        mulhu x15, x1, x11
        not.32 x16, x12
        and x17, x10, x3
        ; 128-bit a + b, words low to high
        add.32 x20, x10, x14
        addx.32 x21, x11, x15
        rdccr x30
        add x31, x31, x30
        addx.32 x22, x12, x16
        addx.32 x23, x13, x17
        rdccr x30
        add x31, x31, x30
        ; 128-bit a - b, with a .nf op between (reads X, keeps it)
        sub.32 x24, x10, x14
        subx.32.nf x29, x11, x15      ; X unchanged
        subx.32 x25, x11, x15
        subx.32 x26, x12, x16
        cmp.32 x26, x12               ; NZVC only: X must survive it
        subx.32 x27, x13, x17
        rdccr x30
        add x31, x31, x30
        ; 128-bit negate: Z starts set (wrccr) and sticks while words are 0
        addi x30, x0, 4
        wrccr x30
        negx.32 x20, x20
        negx.32 x21, x21
        negx.32 x22, x22
        negx.32 x23, x23
        rdccr x30
        add x31, x31, x30
        ; byte / word chains in the merge forms
        add x28, x10, x0
        add.8 x28, x14
        addx.8 x28, x15
        addx.16 x28, x16
        subx.16 x28, x17
        negx.8 x28, x28
        xor x31, x31, x28
        ; 160-bit rotate left through X, then right, by a few counts
        andi x6, x1, 7
        roxl.32 x20, x20, x6
        roxl.32 x21, x21, x6
        roxl.32 x22, x22, x6
        roxr.16 x23, x6
        roxri.8 x24, 9
        roxri.8z x25, x24, 1
        roxl.32.nf x26, x22, x6
        roxr.32 x27, x26, x6
        rdccr x30
        add x31, x31, x30
        xor x31, x31, x20
        xor x31, x31, x27
        ; packed BCD: 4-byte strings at buf and buf + 16, low byte last
        li x7, 0x7777
        and x7, x10, x7
        li x8, 0x6666
        and x8, x14, x8
        st.32.h x7, 0(x2)
        st.32.h x8, 16(x2)
        addi x30, x0, 4               ; Z set, X clear
        wrccr x30
        addi x9, x0, 3
Lbcd:   add x18, x2, x9
        ld.8u.h x4, 0(x18)
        ld.8u.h x5, 16(x18)
        abcd.8 x4, x5
        st.8.h x4, 32(x18)
        sbcd.8.nf x5, x4              ; no flags: the chain's X carries on
        st.8.h x5, 48(x18)
        addi x9, x9, -1
        b.ge x9, x0, Lbcd
        rdccr x30
        add x31, x31, x30
        ld.32.h x4, 32(x2)
        xor x31, x31, x4
        addi x9, x0, 3
Lneg:   add x18, x2, x9
        ld.8u.h x4, 32(x18)
        nbcd.8 x4, x4
        st.8.h x4, 48(x18)
        addi x9, x9, -1
        b.ge x9, x0, Lneg
        ld.32.h x4, 48(x2)
        xor x31, x31, x4
        addi x3, x3, -1
        b.ne x3, x0, Lit
        gexit
