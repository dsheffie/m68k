; writeback stores as a stack: back-to-back pushes (st.32.pre -4(sp)) through
; one base register, pops with loads, post-increment fills, in a loop so the
; pushes overlap in the pipeline and loads read the just-written words.
_start:
        li x2, 0x48000                ; sp
        li x3, 0x48000                ; a fill pointer
        li x1, 0x2545f491
        addi x13, x0, 200
Lp:     slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        st.32.pre.h x1, -4(x2)
        st.32.pre.gd x5, -4(x2)
        st.32.pre.gp x13, -4(x2)
        st.32.pre.ga x2, -4(x2)       ; pushes the old sp
        st.16.pre.h x1, -2(x2)
        st.16.pre.h x5, -2(x2)
        st.8.pre.h x1, -1(x2)
        st.8.pre.h x5, -1(x2)
        st.8.pre.h x13, -1(x2)
        st.8.pre.h x0, -1(x2)
        ld.32.h x20, 0(x2)            ; the four bytes just pushed
        ld.16u.h x21, 4(x2)
        ld.32.h x22, 8(x2)
        ld.32.gd x23, 12(x2)
        ld.32.h x24, 16(x2)
        ld.32.h x25, 20(x2)
        add x26, x20, x21
        add x26, x26, x22
        add x26, x26, x23
        addi x2, x2, 24                ; pop
        st.32.post.h x26, 4(x3)
        st.16.post.gd x1, 2(x3)
        st.8.post.gp x5, 1(x3)
        st.8.post.ga x13, 1(x3)
        ld.32.h x27, -8(x3)
        ld.16u.h x28, -4(x3)
        ld.8u.h x29, -1(x3)
        andi x30, x1, 1
        b.eq x30, x0, Ls
        st.32.pre.h x27, -4(x2)       ; an unbalanced push half the time ...
        addi x2, x2, 4                ; ... and its pop
Ls:     addi x13, x13, -1
        b.ne x13, x0, Lp
        ld.32.h x31, -4(x2)
        gexit
