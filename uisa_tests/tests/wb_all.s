; writeback stores st.N.pre / st.N.post: every size and address space,
; positive, negative and zero displacements, rd == rs2 (the old base is
; stored), each read back with loads at the written address and around it.
; The checker compares registers at every retirement and memory at the end.
_start:
        li x2, 0x40100                ; the base, walked up and down
        li x5, 0x8badf00d
        li x6, 0x01234567
        li x7, 0xfedcba98
        li x2, 0x40140
        st.8.pre.h x5, 1(x2)
        ld.8u.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.h x6, 1(x2)
        ld.8u.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.h x7, 1(x2)
        ld.8u.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.h x2, 1(x2)
        ld.8u.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.h x5, -1(x2)
        ld.8u.h x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.h x6, -1(x2)
        ld.8u.h x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.h x7, -1(x2)
        ld.8u.h x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.h x2, -1(x2)
        ld.8u.h x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.pre.h x5, 0(x2)
        ld.8u.h x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.pre.h x6, 0(x2)
        ld.8u.h x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.pre.h x7, 0(x2)
        ld.8u.h x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.pre.h x2, 0(x2)
        ld.8u.h x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.pre.h x5, 31(x2)
        ld.8u.h x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.pre.h x6, 31(x2)
        ld.8u.h x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.pre.h x7, 31(x2)
        ld.8u.h x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.pre.h x2, 31(x2)
        ld.8u.h x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.h x5, -32(x2)
        ld.8u.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.h x6, -32(x2)
        ld.8u.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.h x7, -32(x2)
        ld.8u.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.h x2, -32(x2)
        ld.8u.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.h x5, 7(x2)
        ld.8u.h x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.h x6, 7(x2)
        ld.8u.h x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.h x7, 7(x2)
        ld.8u.h x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.h x2, 7(x2)
        ld.8u.h x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.h x5, 1(x2)
        ld.8u.h x11, -1(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.h x6, 1(x2)
        ld.8u.h x12, -1(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.h x7, 1(x2)
        ld.8u.h x13, -1(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.h x2, 1(x2)
        ld.8u.h x14, -1(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.h x5, -1(x2)
        ld.8u.h x15, 1(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.h x6, -1(x2)
        ld.8u.h x16, 1(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.h x7, -1(x2)
        ld.8u.h x17, 1(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.h x2, -1(x2)
        ld.8u.h x10, 1(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.post.h x5, 0(x2)
        ld.8u.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.post.h x6, 0(x2)
        ld.8u.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.post.h x7, 0(x2)
        ld.8u.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.post.h x2, 0(x2)
        ld.8u.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.post.h x5, 31(x2)
        ld.8u.h x15, -31(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.post.h x6, 31(x2)
        ld.8u.h x16, -31(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.post.h x7, 31(x2)
        ld.8u.h x17, -31(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.post.h x2, 31(x2)
        ld.8u.h x10, -31(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.h x5, -32(x2)
        ld.8u.h x11, 32(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.h x6, -32(x2)
        ld.8u.h x12, 32(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.h x7, -32(x2)
        ld.8u.h x13, 32(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.h x2, -32(x2)
        ld.8u.h x14, 32(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.h x5, 7(x2)
        ld.8u.h x15, -7(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.h x6, 7(x2)
        ld.8u.h x16, -7(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.h x7, 7(x2)
        ld.8u.h x17, -7(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.h x2, 7(x2)
        ld.8u.h x10, -7(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.gd x5, 1(x2)
        ld.8u.gd x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.gd x6, 1(x2)
        ld.8u.gd x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.gd x7, 1(x2)
        ld.8u.gd x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.gd x2, 1(x2)
        ld.8u.gd x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.gd x5, -1(x2)
        ld.8u.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.gd x6, -1(x2)
        ld.8u.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.gd x7, -1(x2)
        ld.8u.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.gd x2, -1(x2)
        ld.8u.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.pre.gd x5, 0(x2)
        ld.8u.gd x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.pre.gd x6, 0(x2)
        ld.8u.gd x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.pre.gd x7, 0(x2)
        ld.8u.gd x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.pre.gd x2, 0(x2)
        ld.8u.gd x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.pre.gd x5, 31(x2)
        ld.8u.gd x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.pre.gd x6, 31(x2)
        ld.8u.gd x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.pre.gd x7, 31(x2)
        ld.8u.gd x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.pre.gd x2, 31(x2)
        ld.8u.gd x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.gd x5, -32(x2)
        ld.8u.gd x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.gd x6, -32(x2)
        ld.8u.gd x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.gd x7, -32(x2)
        ld.8u.gd x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.gd x2, -32(x2)
        ld.8u.gd x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.gd x5, 7(x2)
        ld.8u.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.gd x6, 7(x2)
        ld.8u.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.gd x7, 7(x2)
        ld.8u.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.gd x2, 7(x2)
        ld.8u.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.gd x5, 1(x2)
        ld.8u.gd x11, -1(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.gd x6, 1(x2)
        ld.8u.gd x12, -1(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.gd x7, 1(x2)
        ld.8u.gd x13, -1(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.gd x2, 1(x2)
        ld.8u.gd x14, -1(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.gd x5, -1(x2)
        ld.8u.gd x15, 1(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.gd x6, -1(x2)
        ld.8u.gd x16, 1(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.gd x7, -1(x2)
        ld.8u.gd x17, 1(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.gd x2, -1(x2)
        ld.8u.gd x10, 1(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.post.gd x5, 0(x2)
        ld.8u.gd x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.post.gd x6, 0(x2)
        ld.8u.gd x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.post.gd x7, 0(x2)
        ld.8u.gd x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.post.gd x2, 0(x2)
        ld.8u.gd x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.post.gd x5, 31(x2)
        ld.8u.gd x15, -31(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.post.gd x6, 31(x2)
        ld.8u.gd x16, -31(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.post.gd x7, 31(x2)
        ld.8u.gd x17, -31(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.post.gd x2, 31(x2)
        ld.8u.gd x10, -31(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.gd x5, -32(x2)
        ld.8u.gd x11, 32(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.gd x6, -32(x2)
        ld.8u.gd x12, 32(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.gd x7, -32(x2)
        ld.8u.gd x13, 32(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.gd x2, -32(x2)
        ld.8u.gd x14, 32(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.gd x5, 7(x2)
        ld.8u.gd x15, -7(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.gd x6, 7(x2)
        ld.8u.gd x16, -7(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.gd x7, 7(x2)
        ld.8u.gd x17, -7(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.gd x2, 7(x2)
        ld.8u.gd x10, -7(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.gp x5, 1(x2)
        ld.8u.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.gp x6, 1(x2)
        ld.8u.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.gp x7, 1(x2)
        ld.8u.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.gp x2, 1(x2)
        ld.8u.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.gp x5, -1(x2)
        ld.8u.gp x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.gp x6, -1(x2)
        ld.8u.gp x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.gp x7, -1(x2)
        ld.8u.gp x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.gp x2, -1(x2)
        ld.8u.gp x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.pre.gp x5, 0(x2)
        ld.8u.gp x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.pre.gp x6, 0(x2)
        ld.8u.gp x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.pre.gp x7, 0(x2)
        ld.8u.gp x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.pre.gp x2, 0(x2)
        ld.8u.gp x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.pre.gp x5, 31(x2)
        ld.8u.gp x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.pre.gp x6, 31(x2)
        ld.8u.gp x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.pre.gp x7, 31(x2)
        ld.8u.gp x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.pre.gp x2, 31(x2)
        ld.8u.gp x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.gp x5, -32(x2)
        ld.8u.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.gp x6, -32(x2)
        ld.8u.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.gp x7, -32(x2)
        ld.8u.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.gp x2, -32(x2)
        ld.8u.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.gp x5, 7(x2)
        ld.8u.gp x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.gp x6, 7(x2)
        ld.8u.gp x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.gp x7, 7(x2)
        ld.8u.gp x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.gp x2, 7(x2)
        ld.8u.gp x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.gp x5, 1(x2)
        ld.8u.gp x11, -1(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.gp x6, 1(x2)
        ld.8u.gp x12, -1(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.gp x7, 1(x2)
        ld.8u.gp x13, -1(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.gp x2, 1(x2)
        ld.8u.gp x14, -1(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.gp x5, -1(x2)
        ld.8u.gp x15, 1(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.gp x6, -1(x2)
        ld.8u.gp x16, 1(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.gp x7, -1(x2)
        ld.8u.gp x17, 1(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.gp x2, -1(x2)
        ld.8u.gp x10, 1(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.post.gp x5, 0(x2)
        ld.8u.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.post.gp x6, 0(x2)
        ld.8u.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.post.gp x7, 0(x2)
        ld.8u.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.post.gp x2, 0(x2)
        ld.8u.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.post.gp x5, 31(x2)
        ld.8u.gp x15, -31(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.post.gp x6, 31(x2)
        ld.8u.gp x16, -31(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.post.gp x7, 31(x2)
        ld.8u.gp x17, -31(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.post.gp x2, 31(x2)
        ld.8u.gp x10, -31(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.gp x5, -32(x2)
        ld.8u.gp x11, 32(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.gp x6, -32(x2)
        ld.8u.gp x12, 32(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.gp x7, -32(x2)
        ld.8u.gp x13, 32(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.gp x2, -32(x2)
        ld.8u.gp x14, 32(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.gp x5, 7(x2)
        ld.8u.gp x15, -7(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.gp x6, 7(x2)
        ld.8u.gp x16, -7(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.gp x7, 7(x2)
        ld.8u.gp x17, -7(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.gp x2, 7(x2)
        ld.8u.gp x10, -7(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.ga x5, 1(x2)
        ld.8u.ga x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.ga x6, 1(x2)
        ld.8u.ga x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.ga x7, 1(x2)
        ld.8u.ga x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.ga x2, 1(x2)
        ld.8u.ga x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.ga x5, -1(x2)
        ld.8u.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.ga x6, -1(x2)
        ld.8u.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.ga x7, -1(x2)
        ld.8u.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.ga x2, -1(x2)
        ld.8u.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.pre.ga x5, 0(x2)
        ld.8u.ga x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.pre.ga x6, 0(x2)
        ld.8u.ga x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.pre.ga x7, 0(x2)
        ld.8u.ga x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.pre.ga x2, 0(x2)
        ld.8u.ga x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.pre.ga x5, 31(x2)
        ld.8u.ga x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.pre.ga x6, 31(x2)
        ld.8u.ga x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.pre.ga x7, 31(x2)
        ld.8u.ga x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.pre.ga x2, 31(x2)
        ld.8u.ga x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.pre.ga x5, -32(x2)
        ld.8u.ga x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.pre.ga x6, -32(x2)
        ld.8u.ga x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.pre.ga x7, -32(x2)
        ld.8u.ga x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.pre.ga x2, -32(x2)
        ld.8u.ga x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.pre.ga x5, 7(x2)
        ld.8u.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.pre.ga x6, 7(x2)
        ld.8u.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.pre.ga x7, 7(x2)
        ld.8u.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.pre.ga x2, 7(x2)
        ld.8u.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.ga x5, 1(x2)
        ld.8u.ga x11, -1(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.ga x6, 1(x2)
        ld.8u.ga x12, -1(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.ga x7, 1(x2)
        ld.8u.ga x13, -1(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.ga x2, 1(x2)
        ld.8u.ga x14, -1(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.ga x5, -1(x2)
        ld.8u.ga x15, 1(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.ga x6, -1(x2)
        ld.8u.ga x16, 1(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.ga x7, -1(x2)
        ld.8u.ga x17, 1(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.ga x2, -1(x2)
        ld.8u.ga x10, 1(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.8.post.ga x5, 0(x2)
        ld.8u.ga x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.8.post.ga x6, 0(x2)
        ld.8u.ga x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.8.post.ga x7, 0(x2)
        ld.8u.ga x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.8.post.ga x2, 0(x2)
        ld.8u.ga x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.8.post.ga x5, 31(x2)
        ld.8u.ga x15, -31(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.8.post.ga x6, 31(x2)
        ld.8u.ga x16, -31(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.8.post.ga x7, 31(x2)
        ld.8u.ga x17, -31(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.8.post.ga x2, 31(x2)
        ld.8u.ga x10, -31(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.8.post.ga x5, -32(x2)
        ld.8u.ga x11, 32(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.8.post.ga x6, -32(x2)
        ld.8u.ga x12, 32(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.8.post.ga x7, -32(x2)
        ld.8u.ga x13, 32(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.8.post.ga x2, -32(x2)
        ld.8u.ga x14, 32(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.8.post.ga x5, 7(x2)
        ld.8u.ga x15, -7(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.8.post.ga x6, 7(x2)
        ld.8u.ga x16, -7(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.8.post.ga x7, 7(x2)
        ld.8u.ga x17, -7(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.8.post.ga x2, 7(x2)
        ld.8u.ga x10, -7(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.h x5, 2(x2)
        ld.16u.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.h x6, 2(x2)
        ld.16u.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.h x7, 2(x2)
        ld.16u.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.h x2, 2(x2)
        ld.16u.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.pre.h x5, -2(x2)
        ld.16u.h x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.pre.h x6, -2(x2)
        ld.16u.h x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.pre.h x7, -2(x2)
        ld.16u.h x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.pre.h x2, -2(x2)
        ld.16u.h x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.h x5, 0(x2)
        ld.16u.h x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.h x6, 0(x2)
        ld.16u.h x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.h x7, 0(x2)
        ld.16u.h x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.h x2, 0(x2)
        ld.16u.h x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.pre.h x5, 30(x2)
        ld.16u.h x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.pre.h x6, 30(x2)
        ld.16u.h x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.pre.h x7, 30(x2)
        ld.16u.h x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.pre.h x2, 30(x2)
        ld.16u.h x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.h x5, -32(x2)
        ld.16u.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.h x6, -32(x2)
        ld.16u.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.h x7, -32(x2)
        ld.16u.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.h x2, -32(x2)
        ld.16u.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.h x5, 2(x2)
        ld.16u.h x15, -2(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.h x6, 2(x2)
        ld.16u.h x16, -2(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.h x7, 2(x2)
        ld.16u.h x17, -2(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.h x2, 2(x2)
        ld.16u.h x10, -2(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.post.h x5, -2(x2)
        ld.16u.h x11, 2(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.post.h x6, -2(x2)
        ld.16u.h x12, 2(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.post.h x7, -2(x2)
        ld.16u.h x13, 2(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.post.h x2, -2(x2)
        ld.16u.h x14, 2(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.h x5, 0(x2)
        ld.16u.h x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.h x6, 0(x2)
        ld.16u.h x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.h x7, 0(x2)
        ld.16u.h x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.h x2, 0(x2)
        ld.16u.h x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.post.h x5, 30(x2)
        ld.16u.h x11, -30(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.post.h x6, 30(x2)
        ld.16u.h x12, -30(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.post.h x7, 30(x2)
        ld.16u.h x13, -30(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.post.h x2, 30(x2)
        ld.16u.h x14, -30(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.h x5, -32(x2)
        ld.16u.h x15, 32(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.h x6, -32(x2)
        ld.16u.h x16, 32(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.h x7, -32(x2)
        ld.16u.h x17, 32(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.h x2, -32(x2)
        ld.16u.h x10, 32(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.gd x5, 2(x2)
        ld.16u.gd x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.gd x6, 2(x2)
        ld.16u.gd x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.gd x7, 2(x2)
        ld.16u.gd x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.gd x2, 2(x2)
        ld.16u.gd x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.pre.gd x5, -2(x2)
        ld.16u.gd x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.pre.gd x6, -2(x2)
        ld.16u.gd x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.pre.gd x7, -2(x2)
        ld.16u.gd x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.pre.gd x2, -2(x2)
        ld.16u.gd x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.gd x5, 0(x2)
        ld.16u.gd x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.gd x6, 0(x2)
        ld.16u.gd x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.gd x7, 0(x2)
        ld.16u.gd x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.gd x2, 0(x2)
        ld.16u.gd x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.pre.gd x5, 30(x2)
        ld.16u.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.pre.gd x6, 30(x2)
        ld.16u.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.pre.gd x7, 30(x2)
        ld.16u.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.pre.gd x2, 30(x2)
        ld.16u.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.gd x5, -32(x2)
        ld.16u.gd x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.gd x6, -32(x2)
        ld.16u.gd x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.gd x7, -32(x2)
        ld.16u.gd x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.gd x2, -32(x2)
        ld.16u.gd x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.gd x5, 2(x2)
        ld.16u.gd x15, -2(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.gd x6, 2(x2)
        ld.16u.gd x16, -2(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.gd x7, 2(x2)
        ld.16u.gd x17, -2(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.gd x2, 2(x2)
        ld.16u.gd x10, -2(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.post.gd x5, -2(x2)
        ld.16u.gd x11, 2(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.post.gd x6, -2(x2)
        ld.16u.gd x12, 2(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.post.gd x7, -2(x2)
        ld.16u.gd x13, 2(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.post.gd x2, -2(x2)
        ld.16u.gd x14, 2(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.gd x5, 0(x2)
        ld.16u.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.gd x6, 0(x2)
        ld.16u.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.gd x7, 0(x2)
        ld.16u.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.gd x2, 0(x2)
        ld.16u.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.post.gd x5, 30(x2)
        ld.16u.gd x11, -30(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.post.gd x6, 30(x2)
        ld.16u.gd x12, -30(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.post.gd x7, 30(x2)
        ld.16u.gd x13, -30(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.post.gd x2, 30(x2)
        ld.16u.gd x14, -30(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.gd x5, -32(x2)
        ld.16u.gd x15, 32(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.gd x6, -32(x2)
        ld.16u.gd x16, 32(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.gd x7, -32(x2)
        ld.16u.gd x17, 32(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.gd x2, -32(x2)
        ld.16u.gd x10, 32(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.gp x5, 2(x2)
        ld.16u.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.gp x6, 2(x2)
        ld.16u.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.gp x7, 2(x2)
        ld.16u.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.gp x2, 2(x2)
        ld.16u.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.pre.gp x5, -2(x2)
        ld.16u.gp x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.pre.gp x6, -2(x2)
        ld.16u.gp x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.pre.gp x7, -2(x2)
        ld.16u.gp x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.pre.gp x2, -2(x2)
        ld.16u.gp x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.gp x5, 0(x2)
        ld.16u.gp x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.gp x6, 0(x2)
        ld.16u.gp x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.gp x7, 0(x2)
        ld.16u.gp x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.gp x2, 0(x2)
        ld.16u.gp x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.pre.gp x5, 30(x2)
        ld.16u.gp x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.pre.gp x6, 30(x2)
        ld.16u.gp x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.pre.gp x7, 30(x2)
        ld.16u.gp x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.pre.gp x2, 30(x2)
        ld.16u.gp x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.gp x5, -32(x2)
        ld.16u.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.gp x6, -32(x2)
        ld.16u.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.gp x7, -32(x2)
        ld.16u.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.gp x2, -32(x2)
        ld.16u.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.gp x5, 2(x2)
        ld.16u.gp x15, -2(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.gp x6, 2(x2)
        ld.16u.gp x16, -2(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.gp x7, 2(x2)
        ld.16u.gp x17, -2(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.gp x2, 2(x2)
        ld.16u.gp x10, -2(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.post.gp x5, -2(x2)
        ld.16u.gp x11, 2(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.post.gp x6, -2(x2)
        ld.16u.gp x12, 2(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.post.gp x7, -2(x2)
        ld.16u.gp x13, 2(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.post.gp x2, -2(x2)
        ld.16u.gp x14, 2(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.gp x5, 0(x2)
        ld.16u.gp x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.gp x6, 0(x2)
        ld.16u.gp x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.gp x7, 0(x2)
        ld.16u.gp x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.gp x2, 0(x2)
        ld.16u.gp x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.post.gp x5, 30(x2)
        ld.16u.gp x11, -30(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.post.gp x6, 30(x2)
        ld.16u.gp x12, -30(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.post.gp x7, 30(x2)
        ld.16u.gp x13, -30(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.post.gp x2, 30(x2)
        ld.16u.gp x14, -30(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.gp x5, -32(x2)
        ld.16u.gp x15, 32(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.gp x6, -32(x2)
        ld.16u.gp x16, 32(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.gp x7, -32(x2)
        ld.16u.gp x17, 32(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.gp x2, -32(x2)
        ld.16u.gp x10, 32(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.ga x5, 2(x2)
        ld.16u.ga x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.ga x6, 2(x2)
        ld.16u.ga x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.ga x7, 2(x2)
        ld.16u.ga x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.ga x2, 2(x2)
        ld.16u.ga x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.pre.ga x5, -2(x2)
        ld.16u.ga x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.pre.ga x6, -2(x2)
        ld.16u.ga x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.pre.ga x7, -2(x2)
        ld.16u.ga x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.pre.ga x2, -2(x2)
        ld.16u.ga x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.pre.ga x5, 0(x2)
        ld.16u.ga x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.pre.ga x6, 0(x2)
        ld.16u.ga x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.pre.ga x7, 0(x2)
        ld.16u.ga x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.pre.ga x2, 0(x2)
        ld.16u.ga x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.pre.ga x5, 30(x2)
        ld.16u.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.pre.ga x6, 30(x2)
        ld.16u.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.pre.ga x7, 30(x2)
        ld.16u.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.pre.ga x2, 30(x2)
        ld.16u.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.pre.ga x5, -32(x2)
        ld.16u.ga x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.pre.ga x6, -32(x2)
        ld.16u.ga x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.pre.ga x7, -32(x2)
        ld.16u.ga x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.pre.ga x2, -32(x2)
        ld.16u.ga x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.ga x5, 2(x2)
        ld.16u.ga x15, -2(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.ga x6, 2(x2)
        ld.16u.ga x16, -2(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.ga x7, 2(x2)
        ld.16u.ga x17, -2(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.ga x2, 2(x2)
        ld.16u.ga x10, -2(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.16.post.ga x5, -2(x2)
        ld.16u.ga x11, 2(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.16.post.ga x6, -2(x2)
        ld.16u.ga x12, 2(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.16.post.ga x7, -2(x2)
        ld.16u.ga x13, 2(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.16.post.ga x2, -2(x2)
        ld.16u.ga x14, 2(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.16.post.ga x5, 0(x2)
        ld.16u.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.16.post.ga x6, 0(x2)
        ld.16u.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.16.post.ga x7, 0(x2)
        ld.16u.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.16.post.ga x2, 0(x2)
        ld.16u.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.16.post.ga x5, 30(x2)
        ld.16u.ga x11, -30(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.16.post.ga x6, 30(x2)
        ld.16u.ga x12, -30(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.16.post.ga x7, 30(x2)
        ld.16u.ga x13, -30(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.16.post.ga x2, 30(x2)
        ld.16u.ga x14, -30(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.16.post.ga x5, -32(x2)
        ld.16u.ga x15, 32(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.16.post.ga x6, -32(x2)
        ld.16u.ga x16, 32(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.16.post.ga x7, -32(x2)
        ld.16u.ga x17, 32(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.16.post.ga x2, -32(x2)
        ld.16u.ga x10, 32(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.h x5, 4(x2)
        ld.32.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.h x6, 4(x2)
        ld.32.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.h x7, 4(x2)
        ld.32.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.h x2, 4(x2)
        ld.32.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.pre.h x5, -4(x2)
        ld.32.h x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.pre.h x6, -4(x2)
        ld.32.h x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.pre.h x7, -4(x2)
        ld.32.h x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.pre.h x2, -4(x2)
        ld.32.h x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.h x5, 0(x2)
        ld.32.h x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.h x6, 0(x2)
        ld.32.h x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.h x7, 0(x2)
        ld.32.h x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.h x2, 0(x2)
        ld.32.h x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.pre.h x5, 28(x2)
        ld.32.h x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.pre.h x6, 28(x2)
        ld.32.h x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.pre.h x7, 28(x2)
        ld.32.h x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.pre.h x2, 28(x2)
        ld.32.h x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.h x5, -32(x2)
        ld.32.h x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.h x6, -32(x2)
        ld.32.h x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.h x7, -32(x2)
        ld.32.h x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.h x2, -32(x2)
        ld.32.h x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.h x5, 4(x2)
        ld.32.h x15, -4(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.h x6, 4(x2)
        ld.32.h x16, -4(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.h x7, 4(x2)
        ld.32.h x17, -4(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.h x2, 4(x2)
        ld.32.h x10, -4(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.post.h x5, -4(x2)
        ld.32.h x11, 4(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.post.h x6, -4(x2)
        ld.32.h x12, 4(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.post.h x7, -4(x2)
        ld.32.h x13, 4(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.post.h x2, -4(x2)
        ld.32.h x14, 4(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.h x5, 0(x2)
        ld.32.h x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.h x6, 0(x2)
        ld.32.h x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.h x7, 0(x2)
        ld.32.h x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.h x2, 0(x2)
        ld.32.h x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.post.h x5, 28(x2)
        ld.32.h x11, -28(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.post.h x6, 28(x2)
        ld.32.h x12, -28(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.post.h x7, 28(x2)
        ld.32.h x13, -28(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.post.h x2, 28(x2)
        ld.32.h x14, -28(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.h x5, -32(x2)
        ld.32.h x15, 32(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.h x6, -32(x2)
        ld.32.h x16, 32(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.h x7, -32(x2)
        ld.32.h x17, 32(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.h x2, -32(x2)
        ld.32.h x10, 32(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.gd x5, 4(x2)
        ld.32.gd x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.gd x6, 4(x2)
        ld.32.gd x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.gd x7, 4(x2)
        ld.32.gd x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.gd x2, 4(x2)
        ld.32.gd x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.pre.gd x5, -4(x2)
        ld.32.gd x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.pre.gd x6, -4(x2)
        ld.32.gd x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.pre.gd x7, -4(x2)
        ld.32.gd x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.pre.gd x2, -4(x2)
        ld.32.gd x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.gd x5, 0(x2)
        ld.32.gd x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.gd x6, 0(x2)
        ld.32.gd x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.gd x7, 0(x2)
        ld.32.gd x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.gd x2, 0(x2)
        ld.32.gd x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.pre.gd x5, 28(x2)
        ld.32.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.pre.gd x6, 28(x2)
        ld.32.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.pre.gd x7, 28(x2)
        ld.32.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.pre.gd x2, 28(x2)
        ld.32.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.gd x5, -32(x2)
        ld.32.gd x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.gd x6, -32(x2)
        ld.32.gd x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.gd x7, -32(x2)
        ld.32.gd x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.gd x2, -32(x2)
        ld.32.gd x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.gd x5, 4(x2)
        ld.32.gd x15, -4(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.gd x6, 4(x2)
        ld.32.gd x16, -4(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.gd x7, 4(x2)
        ld.32.gd x17, -4(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.gd x2, 4(x2)
        ld.32.gd x10, -4(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.post.gd x5, -4(x2)
        ld.32.gd x11, 4(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.post.gd x6, -4(x2)
        ld.32.gd x12, 4(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.post.gd x7, -4(x2)
        ld.32.gd x13, 4(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.post.gd x2, -4(x2)
        ld.32.gd x14, 4(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.gd x5, 0(x2)
        ld.32.gd x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.gd x6, 0(x2)
        ld.32.gd x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.gd x7, 0(x2)
        ld.32.gd x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.gd x2, 0(x2)
        ld.32.gd x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.post.gd x5, 28(x2)
        ld.32.gd x11, -28(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.post.gd x6, 28(x2)
        ld.32.gd x12, -28(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.post.gd x7, 28(x2)
        ld.32.gd x13, -28(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.post.gd x2, 28(x2)
        ld.32.gd x14, -28(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.gd x5, -32(x2)
        ld.32.gd x15, 32(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.gd x6, -32(x2)
        ld.32.gd x16, 32(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.gd x7, -32(x2)
        ld.32.gd x17, 32(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.gd x2, -32(x2)
        ld.32.gd x10, 32(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.gp x5, 4(x2)
        ld.32.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.gp x6, 4(x2)
        ld.32.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.gp x7, 4(x2)
        ld.32.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.gp x2, 4(x2)
        ld.32.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.pre.gp x5, -4(x2)
        ld.32.gp x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.pre.gp x6, -4(x2)
        ld.32.gp x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.pre.gp x7, -4(x2)
        ld.32.gp x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.pre.gp x2, -4(x2)
        ld.32.gp x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.gp x5, 0(x2)
        ld.32.gp x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.gp x6, 0(x2)
        ld.32.gp x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.gp x7, 0(x2)
        ld.32.gp x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.gp x2, 0(x2)
        ld.32.gp x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.pre.gp x5, 28(x2)
        ld.32.gp x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.pre.gp x6, 28(x2)
        ld.32.gp x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.pre.gp x7, 28(x2)
        ld.32.gp x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.pre.gp x2, 28(x2)
        ld.32.gp x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.gp x5, -32(x2)
        ld.32.gp x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.gp x6, -32(x2)
        ld.32.gp x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.gp x7, -32(x2)
        ld.32.gp x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.gp x2, -32(x2)
        ld.32.gp x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.gp x5, 4(x2)
        ld.32.gp x15, -4(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.gp x6, 4(x2)
        ld.32.gp x16, -4(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.gp x7, 4(x2)
        ld.32.gp x17, -4(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.gp x2, 4(x2)
        ld.32.gp x10, -4(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.post.gp x5, -4(x2)
        ld.32.gp x11, 4(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.post.gp x6, -4(x2)
        ld.32.gp x12, 4(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.post.gp x7, -4(x2)
        ld.32.gp x13, 4(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.post.gp x2, -4(x2)
        ld.32.gp x14, 4(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.gp x5, 0(x2)
        ld.32.gp x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.gp x6, 0(x2)
        ld.32.gp x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.gp x7, 0(x2)
        ld.32.gp x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.gp x2, 0(x2)
        ld.32.gp x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.post.gp x5, 28(x2)
        ld.32.gp x11, -28(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.post.gp x6, 28(x2)
        ld.32.gp x12, -28(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.post.gp x7, 28(x2)
        ld.32.gp x13, -28(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.post.gp x2, 28(x2)
        ld.32.gp x14, -28(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.gp x5, -32(x2)
        ld.32.gp x15, 32(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.gp x6, -32(x2)
        ld.32.gp x16, 32(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.gp x7, -32(x2)
        ld.32.gp x17, 32(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.gp x2, -32(x2)
        ld.32.gp x10, 32(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.ga x5, 4(x2)
        ld.32.ga x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.ga x6, 4(x2)
        ld.32.ga x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.ga x7, 4(x2)
        ld.32.ga x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.ga x2, 4(x2)
        ld.32.ga x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, 4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.pre.ga x5, -4(x2)
        ld.32.ga x15, 0(x2)
        li x3, 0x40440
        ld.32.h x21, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.pre.ga x6, -4(x2)
        ld.32.ga x16, 0(x2)
        li x3, 0x40480
        ld.32.h x22, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.pre.ga x7, -4(x2)
        ld.32.ga x17, 0(x2)
        li x3, 0x404c0
        ld.32.h x23, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.pre.ga x2, -4(x2)
        ld.32.ga x10, 0(x2)
        li x3, 0x40100
        ld.32.h x20, -4(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.pre.ga x5, 0(x2)
        ld.32.ga x11, 0(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.pre.ga x6, 0(x2)
        ld.32.ga x12, 0(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.pre.ga x7, 0(x2)
        ld.32.ga x13, 0(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.pre.ga x2, 0(x2)
        ld.32.ga x14, 0(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.pre.ga x5, 28(x2)
        ld.32.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.pre.ga x6, 28(x2)
        ld.32.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.pre.ga x7, 28(x2)
        ld.32.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.pre.ga x2, 28(x2)
        ld.32.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 28(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.pre.ga x5, -32(x2)
        ld.32.ga x11, 0(x2)
        li x3, 0x40340
        ld.32.h x21, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.pre.ga x6, -32(x2)
        ld.32.ga x12, 0(x2)
        li x3, 0x40380
        ld.32.h x22, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.pre.ga x7, -32(x2)
        ld.32.ga x13, 0(x2)
        li x3, 0x403c0
        ld.32.h x23, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.pre.ga x2, -32(x2)
        ld.32.ga x14, 0(x2)
        li x3, 0x40400
        ld.32.h x20, -32(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.ga x5, 4(x2)
        ld.32.ga x15, -4(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.ga x6, 4(x2)
        ld.32.ga x16, -4(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.ga x7, 4(x2)
        ld.32.ga x17, -4(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.ga x2, 4(x2)
        ld.32.ga x10, -4(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40140
        st.32.post.ga x5, -4(x2)
        ld.32.ga x11, 4(x2)
        li x3, 0x40140
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40180
        st.32.post.ga x6, -4(x2)
        ld.32.ga x12, 4(x2)
        li x3, 0x40180
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x401c0
        st.32.post.ga x7, -4(x2)
        ld.32.ga x13, 4(x2)
        li x3, 0x401c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40200
        st.32.post.ga x2, -4(x2)
        ld.32.ga x14, 4(x2)
        li x3, 0x40200
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40240
        st.32.post.ga x5, 0(x2)
        ld.32.ga x15, 0(x2)
        li x3, 0x40240
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40280
        st.32.post.ga x6, 0(x2)
        ld.32.ga x16, 0(x2)
        li x3, 0x40280
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x402c0
        st.32.post.ga x7, 0(x2)
        ld.32.ga x17, 0(x2)
        li x3, 0x402c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40300
        st.32.post.ga x2, 0(x2)
        ld.32.ga x10, 0(x2)
        li x3, 0x40300
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40340
        st.32.post.ga x5, 28(x2)
        ld.32.ga x11, -28(x2)
        li x3, 0x40340
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40380
        st.32.post.ga x6, 28(x2)
        ld.32.ga x12, -28(x2)
        li x3, 0x40380
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x403c0
        st.32.post.ga x7, 28(x2)
        ld.32.ga x13, -28(x2)
        li x3, 0x403c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40400
        st.32.post.ga x2, 28(x2)
        ld.32.ga x14, -28(x2)
        li x3, 0x40400
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40440
        st.32.post.ga x5, -32(x2)
        ld.32.ga x15, 32(x2)
        li x3, 0x40440
        ld.32.h x21, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40480
        st.32.post.ga x6, -32(x2)
        ld.32.ga x16, 32(x2)
        li x3, 0x40480
        ld.32.h x22, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x404c0
        st.32.post.ga x7, -32(x2)
        ld.32.ga x17, 32(x2)
        li x3, 0x404c0
        ld.32.h x23, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        li x2, 0x40100
        st.32.post.ga x2, -32(x2)
        ld.32.ga x10, 32(x2)
        li x3, 0x40100
        ld.32.h x20, 0(x3)
        add x24, x2, x0              ; the written-back base
        addi x6, x6, 0x123
        xor x7, x7, x6
        ; rs1 = rd = x0: a store at the absolute displacement, no writeback
        st.32.pre.h x5, 16(x0)
        ld.32.h x9, 16(x0)
        st.8.post.gd x6, -1(x0)
        ld.8u.h x9, 0(x0)
        gexit
