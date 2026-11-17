; loads and stores: every size and alignment, sign and zero extension, every
; address space (all one flat memory), store-to-load, overlapping stores
_start:
        li x1, 0x20000                ; buffer
        li x2, 0x8091a2b3
        li x3, 0xc4d5e6f7
        st.32.h x2, 0(x1)
        st.32.gd x3, 4(x1)
        ld.32.h x4, 0(x1)
        ld.32.gp x5, 4(x1)
        ; bytes at each offset, both extensions, each space
        ld.8u.h x6, 0(x1)
        ld.8u.gd x7, 1(x1)
        ld.8s.gp x8, 2(x1)
        ld.8s.ga x9, 3(x1)
        ld.8u.h x10, 4(x1)
        ld.8s.gd x11, 5(x1)
        ld.8u.gp x12, 6(x1)
        ld.8s.ga x13, 7(x1)
        ; halfwords at both offsets
        ld.16u.h x14, 0(x1)
        ld.16s.gd x15, 2(x1)
        ld.16s.gp x16, 4(x1)
        ld.16u.ga x17, 6(x1)
        ; byte and halfword stores into a word, read back
        st.8.h x3, 8(x1)
        st.8.gd x2, 9(x1)
        st.8.gp x3, 10(x1)
        st.8.ga x2, 11(x1)
        ld.32.h x18, 8(x1)
        st.16.h x2, 12(x1)
        st.16.gd x3, 14(x1)
        ld.32.ga x19, 12(x1)
        ld.16s.h x20, 12(x1)
        ; negative displacements, the 12-bit range
        addi x21, x1, 2047
        st.32.h x2, -2047(x21)        ; = x1 + 0
        ld.32.gd x22, -2047(x21)
        st.16.gd x3, 2000(x1)
        ld.16u.gd x23, 2000(x1)
        ; a store loop then a load loop (stores drain while loads run)
        addi x24, x0, 0
        addi x25, x0, 64
Lst:    slli x26, x24, 2
        add x27, x1, x26
        mul x28, x24, x2
        st.32.h x28, 256(x27)
        st.8.gd x24, 1024(x24)
        addi x24, x24, 1
        b.ne x24, x25, Lst
        addi x24, x0, 0
        addi x29, x0, 0
Lld:    slli x26, x24, 2
        add x27, x1, x26
        ld.32.h x28, 256(x27)
        add x29, x29, x28
        ld.8u.gp x28, 1024(x24)
        add x29, x29, x28
        addi x24, x24, 1
        b.ne x24, x25, Lld
        ; a load to x0 still accesses memory, without effect
        ld.32.h x0, 0(x1)
        ; data the image put in memory
        li x30, 0x30000
        ld.32.h d0, 0(x30)
        ld.16s.h d1, 6(x30)
        ld.8u.h d2, 11(x30)
        gexit

.data 0x30000
.word 0x11223344 0x5566fff8 0x99aabbcc
