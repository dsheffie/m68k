; writeback-store stress: a random mix of st.N.pre / st.N.post (every size
; and space, both signs) through four base registers, loads from the written
; addresses, ALU ops on the bases and data, rd == rs2, and data-dependent
; branches, in a loop (generated, fixed seed)
_start:
        li x1, 0x2545f491
        addi x13, x0, 120
Lt:
        li x2, 0x50000
        li x3, 0x50400
        li x4, 0x50800
        li x8, 0x50c00
        slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        st.8.post.gp x8, 21(x8)
        xor x9, x7, x11
        ld.8u.gp x7, 52(x8)
        st.8.h x6, 2(x4)
        xor x6, x6, x6
        ld.8u.gp x9, -36(x2)
        or x6, x1, x7
        st.8.post.h x1, -8(x3)
        st.8.pre.gp x7, 4(x8)
        st.16.post.gd x2, 12(x3)
        ld.32.gd x7, 12(x3)
        st.8.h x6, -58(x8)
        ld.32.h x12, 48(x3)
        st.8.pre.h x7, 12(x2)
        st.16.pre.h x6, 14(x4)
        st.16.pre.gd x13, 4(x4)
        andi x9, x1, 4
        b.eq x9, x0, Lk1
        st.32.post.gp x7, -4(x3)
Lk1:
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        ld.8u.ga x9, 53(x8)
        st.32.pre.gp x6, 0(x3)
        st.8.h x6, 33(x4)
        st.8.h x5, -51(x8)
        sub x6, x6, x5
        st.8.h x6, -36(x2)
        st.8.pre.gp x4, -14(x4)
        st.8.pre.gp x8, 11(x8)
        ld.8s.ga x10, 17(x8)
        st.8.h x6, 42(x2)
        andi x8, x8, 0x3fc
        li x9, 0x50c00
        add x8, x8, x9
        st.16.post.ga x4, 4(x4)
        xor x9, x1, x1
        andi x9, x5, 32
        b.eq x9, x0, Lk2
        st.8.post.gd x7, -4(x2)
Lk2:
        ld.8u.gd x12, 47(x4)
        st.16.post.h x4, 2(x4)
        st.16.post.gd x1, 24(x4)
        ld.8u.gd x9, 9(x4)
        add x9, x6, x1
        andi x3, x3, 0x3fc
        li x9, 0x50400
        add x3, x3, x9
        andi x3, x3, 0x3fc
        li x9, 0x50400
        add x3, x3, x9
        ld.8u.h x12, 44(x8)
        st.8.post.gp x1, -2(x8)
        st.8.post.ga x4, 12(x3)
        ld.32.h x11, -52(x3)
        st.16.pre.gp x1, 24(x4)
        st.8.pre.ga x5, -6(x4)
        ld.8u.gd x9, -51(x8)
        andi x9, x6, 8
        b.eq x9, x0, Lk3
        st.16.post.gd x7, -4(x2)
Lk3:
        or x7, x5, x1
        add x7, x9, x6
        st.16.post.h x13, -32(x3)
        st.32.post.gd x13, -20(x3)
        st.16.pre.gp x1, 26(x4)
        st.8.post.gd x6, -32(x3)
        add x9, x5, x11
        st.16.pre.ga x2, 28(x3)
        st.8.h x1, -10(x8)
        andi x9, x7, 16
        b.eq x9, x0, Lk4
        st.8.post.ga x7, -2(x4)
Lk4:
        andi x9, x7, 16
        b.eq x9, x0, Lk5
        st.8.post.ga x7, 4(x3)
Lk5:
        st.8.pre.h x6, 30(x8)
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        ld.8u.gd x7, -6(x8)
        st.8.post.gd x5, 31(x8)
        add x7, x9, x7
        andi x8, x8, 0x3fc
        li x9, 0x50c00
        add x8, x8, x9
        ld.8s.ga x7, -59(x2)
        add x6, x7, x11
        add x9, x6, x6
        st.8.pre.ga x13, 9(x8)
        st.16.pre.gd x2, 16(x4)
        st.8.h x1, 13(x2)
        xor x6, x5, x7
        st.8.post.ga x3, 12(x8)
        st.8.h x1, -58(x3)
        andi x9, x6, 8
        b.eq x9, x0, Lk6
        st.8.post.h x7, -1(x8)
Lk6:
        st.8.post.gd x7, 20(x8)
        st.16.post.gd x8, -28(x4)
        st.8.h x6, 61(x2)
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        st.16.post.h x6, 0(x3)
        ld.16u.gp x10, -54(x4)
        ld.16u.gp x12, 36(x2)
        st.8.pre.gd x6, 27(x8)
        st.8.h x5, -25(x2)
        st.16.pre.gp x7, -12(x4)
        ld.8u.gp x12, 56(x3)
        ld.32.h x7, -44(x2)
        ld.8s.gp x10, 34(x2)
        ld.8u.h x9, -31(x8)
        st.16.post.gd x2, -20(x3)
        st.8.h x6, 40(x2)
        st.8.post.gp x13, -8(x2)
        xor x6, x10, x5
        st.16.pre.gd x2, -24(x2)
        st.8.post.gp x6, 12(x2)
        st.16.pre.ga x1, -12(x3)
        add x6, x10, x1
        andi x9, x5, 4
        b.eq x9, x0, Lk7
        st.16.post.gp x7, 4(x2)
Lk7:
        st.16.pre.gp x4, -8(x4)
        ld.8s.gd x10, -23(x3)
        st.16.post.gd x2, 0(x2)
        ld.8s.h x12, -60(x8)
        st.8.pre.gd x4, -24(x4)
        ld.8s.gd x11, -64(x8)
        st.8.post.ga x5, 4(x8)
        st.16.pre.gp x8, 24(x2)
        sub x6, x6, x12
        st.16.pre.gd x1, -20(x2)
        st.8.pre.h x13, 25(x8)
        andi x9, x7, 16
        b.eq x9, x0, Lk8
        st.8.post.gd x7, -1(x8)
Lk8:
        st.16.post.ga x2, 24(x4)
        st.16.pre.gp x1, -18(x4)
        ld.8u.gp x11, 57(x8)
        st.8.h x1, 12(x4)
        st.16.post.gd x6, 20(x3)
        ld.16u.gd x10, 0(x4)
        st.16.pre.h x8, -20(x2)
        st.16.pre.gp x13, -14(x4)
        ld.16u.ga x6, -40(x2)
        st.16.post.gp x4, 28(x3)
        ld.8s.gd x6, 59(x4)
        st.16.pre.gp x6, -2(x4)
        st.8.post.gp x5, -6(x8)
        st.8.post.h x8, -20(x3)
        ld.16s.ga x12, -2(x3)
        st.8.post.h x2, 16(x2)
        ld.8u.h x10, 58(x4)
        st.32.post.h x7, -32(x3)
        or x6, x1, x7
        ld.8u.ga x6, -35(x8)
        andi x8, x8, 0x3fc
        li x9, 0x50c00
        add x8, x8, x9
        ld.8s.h x10, -5(x8)
        st.8.pre.gd x6, 14(x8)
        ld.16u.ga x7, 60(x3)
        st.16.post.gp x5, -12(x2)
        st.8.pre.h x6, 22(x8)
        ld.16s.gp x9, -54(x4)
        ld.8s.gd x10, -63(x3)
        st.8.pre.gd x4, -22(x8)
        st.8.h x6, 5(x3)
        andi x9, x1, 1
        b.eq x9, x0, Lk9
        st.8.post.ga x7, -1(x8)
Lk9:
        st.32.pre.gd x2, 0(x3)
        ld.16s.h x9, -4(x4)
        st.16.post.gp x8, 8(x3)
        ld.16u.h x6, -6(x4)
        st.32.pre.ga x3, -32(x3)
        st.8.h x6, 17(x4)
        st.16.pre.gd x2, 8(x2)
        st.8.post.gd x4, -18(x4)
        st.16.post.h x2, -8(x2)
        st.8.pre.ga x2, 4(x2)
        ld.8u.gd x6, -36(x4)
        andi x9, x7, 4
        b.eq x9, x0, Lk10
        st.8.post.h x7, 1(x8)
Lk10:
        st.8.pre.gd x5, 4(x3)
        ld.8u.gd x11, 58(x8)
        ld.16s.h x9, -26(x2)
        st.32.pre.h x13, -24(x2)
        st.8.pre.h x8, -16(x8)
        st.8.post.gd x6, -2(x8)
        st.8.h x6, -13(x8)
        ld.8u.h x12, 51(x4)
        ld.8s.gd x6, 1(x8)
        st.16.pre.gd x7, -32(x3)
        st.8.post.gd x13, -4(x2)
        andi x2, x2, 0x3fc
        li x9, 0x50000
        add x2, x2, x9
        andi x9, x6, 2
        b.eq x9, x0, Lk11
        st.16.post.h x7, 2(x4)
Lk11:
        ld.16s.gp x10, -50(x4)
        st.8.pre.ga x8, -8(x8)
        ld.8s.gp x6, -28(x4)
        st.8.h x1, -56(x8)
        st.8.h x1, 2(x4)
        ld.16u.gd x10, 30(x4)
        andi x9, x6, 32
        b.eq x9, x0, Lk12
        st.8.post.ga x7, -1(x8)
Lk12:
        sub x7, x9, x5
        st.32.pre.ga x8, 4(x3)
        ld.16u.gd x9, 56(x2)
        st.16.post.ga x6, 16(x2)
        ld.16u.h x10, -58(x4)
        st.32.post.gd x2, 28(x2)
        st.8.pre.gd x13, -32(x4)
        st.8.pre.h x8, -8(x8)
        st.8.h x5, -42(x2)
        st.8.post.ga x13, 4(x3)
        st.32.pre.gd x3, 4(x2)
        sub x6, x7, x12
        st.16.pre.ga x13, -16(x3)
        or x6, x6, x6
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        st.8.h x6, -32(x3)
        andi x9, x5, 2
        b.eq x9, x0, Lk13
        st.32.post.h x7, 4(x2)
Lk13:
        add x7, x6, x7
        st.16.post.gd x1, 22(x4)
        st.8.post.ga x8, 31(x8)
        st.32.pre.ga x6, -28(x3)
        st.16.post.h x3, -20(x2)
        st.8.pre.gp x4, -24(x4)
        ld.32.h x7, -44(x2)
        xor x9, x7, x7
        st.8.post.h x4, -26(x4)
        st.8.pre.ga x13, 3(x8)
        st.8.post.h x7, -24(x2)
        or x6, x1, x12
        ld.8u.gd x11, 28(x4)
        st.8.h x6, 55(x8)
        st.8.post.h x2, -32(x8)
        xor x6, x10, x6
        st.8.h x1, 53(x4)
        st.8.post.h x5, 4(x3)
        st.8.post.gp x2, 26(x4)
        ld.16u.gd x6, -32(x2)
        st.8.post.gd x1, 1(x8)
        st.8.post.gd x8, -21(x8)
        st.32.pre.h x8, -24(x2)
        add x6, x6, x11
        st.8.h x1, 11(x2)
        ld.32.gd x11, -44(x3)
        st.8.post.gp x7, -20(x3)
        st.16.pre.ga x1, -32(x4)
        st.8.post.h x13, 12(x8)
        st.8.h x6, -42(x2)
        add x9, x1, x7
        st.8.pre.h x6, 12(x8)
        st.8.h x5, -43(x3)
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        st.32.post.gp x4, -12(x3)
        st.8.pre.h x3, 0(x3)
        st.8.post.gp x2, 22(x8)
        xor x7, x6, x5
        st.16.post.gp x8, 0(x2)
        st.8.post.ga x5, -20(x3)
        ld.8u.h x6, -20(x4)
        ld.8u.gp x12, 51(x4)
        andi x9, x6, 16
        b.eq x9, x0, Lk14
        st.16.post.gp x7, 2(x4)
Lk14:
        st.8.post.gd x8, 31(x8)
        ld.16s.gd x7, 40(x2)
        ld.8u.gp x6, -29(x8)
        ld.8u.h x11, 1(x4)
        andi x9, x6, 8
        b.eq x9, x0, Lk15
        st.8.post.h x7, -1(x8)
Lk15:
        st.8.post.gp x3, 18(x4)
        st.8.h x1, 15(x3)
        st.8.h x1, 12(x2)
        st.32.pre.gd x1, 16(x3)
        st.8.pre.gp x5, 4(x3)
        ld.8u.ga x11, 25(x4)
        st.8.h x6, -2(x2)
        st.8.h x5, 29(x2)
        st.32.post.ga x3, 4(x2)
        ld.16u.gp x6, -30(x3)
        st.8.post.gp x1, 22(x4)
        st.8.h x5, -46(x4)
        ld.8u.h x9, 53(x4)
        st.8.h x6, 30(x4)
        st.8.h x6, -44(x8)
        or x7, x7, x5
        st.32.post.h x7, 16(x2)
        ld.32.ga x6, -16(x3)
        st.16.pre.ga x4, -6(x4)
        st.16.pre.gp x5, 8(x2)
        ld.16u.ga x11, 50(x2)
        andi x8, x8, 0x3fc
        li x9, 0x50c00
        add x8, x8, x9
        ld.32.h x11, -48(x2)
        st.8.pre.ga x4, -25(x8)
        st.16.pre.gd x1, 10(x4)
        ld.8u.ga x12, 18(x8)
        or x9, x9, x7
        andi x4, x4, 0x3fc
        li x9, 0x50800
        add x4, x4, x9
        ld.8u.gp x9, -10(x4)
        ld.8s.gd x11, 44(x8)
        st.16.pre.ga x5, -24(x2)
        st.8.h x6, -57(x8)
        st.8.pre.gp x6, 18(x4)
        xor x9, x10, x5
        ld.8u.h x9, 46(x8)
        ld.8u.gd x9, -61(x8)
        st.8.post.gd x3, 16(x2)
        ld.16s.ga x6, 44(x2)
        ld.16u.ga x10, 34(x2)
        ld.8u.ga x9, 34(x4)
        sub x6, x9, x12
        st.8.post.gd x13, 6(x4)
        st.32.post.h x5, -12(x3)
        andi x9, x6, 8
        b.eq x9, x0, Lk16
        st.16.post.ga x7, 2(x4)
Lk16:
        st.8.post.h x4, -16(x4)
        andi x9, x7, 1
        b.eq x9, x0, Lk17
        st.16.post.gp x7, 2(x4)
Lk17:
        st.8.pre.h x6, 20(x4)
        andi x9, x7, 8
        b.eq x9, x0, Lk18
        st.8.post.ga x7, -1(x8)
Lk18:
        ld.16u.ga x9, -42(x4)
        st.16.post.ga x3, -16(x4)
        st.16.post.gp x2, -28(x3)
        st.8.post.gd x5, -13(x8)
        st.32.pre.gp x2, -32(x2)
        st.8.pre.gp x6, 20(x4)
        sub x6, x1, x6
        st.8.post.gd x2, 13(x8)
        ld.8u.gd x9, 52(x8)
        ld.16s.ga x10, 4(x4)
        ld.16u.ga x7, -18(x4)
        st.8.post.gd x8, 31(x8)
        st.16.post.gp x13, 8(x4)
        ld.8s.gp x10, 11(x8)
        addi x13, x13, -1
        b.ne x13, x0, Lt
        gexit
