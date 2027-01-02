; expect: gexit
; ld.N.post: every size, a D and an A base, positive, negative and zero
; updates, back-to-back chains, use of the new base by the next op, rd = x0
_start:
        li d5, 0x40104
        li a0, 0x40100
        li d3, 0x40100
        li x6, 0x81f2c384
        li x9, 0x7654e987
        st.32.h x6, 0(a0)
        st.32.h x9, 4(a0)
        st.32.h x9, 8(a0)
        st.32.h x6, 12(a0)
        ld.32.post.h x10, 4(a0)
        ld.32.post.h x11, 4(a0)
        add x12, a0, x10
        ld.8u.post.h x13, 1(d3)
        ld.8s.post.h x14, 1(d3)
        ld.16u.post.h x15, -2(d3)
        ld.16s.post.h x16, 255(d3)
        addi d3, d3, -255
        ld.16s.post.h x17, 0(d3)
        ld.8s.post.h x0, -1(d3)
        ld.8s.h x18, 0(d3)
        ld.32.post.h d4, -256(a0)
        addi a0, a0, 252
        ld.32.post.h a1, -4(a0)
        st.32.post.h a1, 4(a0)
        ld.32.post.h a2, 4(a0)
        li x20, 400
        li a3, 0x40100
Lp:     ld.8u.post.h x21, 2(a3)
        ld.8u.post.h x22, -1(d5)
        andi x23, x20, 3
        b.ne x23, x0, Ln
        addi a3, a3, -4
Ln:     li d5, 0x40104
        add x24, x24, x21
        xor x24, x24, a3
        st.8.post.h x24, 1(d5)
        ld.16u.post.h x22, -6(a3)
        addi a3, a3, 6
        addi x20, x20, -1
        b.ne x20, x0, Lp
        gexit
