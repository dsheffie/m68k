; args: --crack 15
; the ICQ (core.sv) under stress: every crackable instruction is a flow
; (decode_uisa.sv crack 15: writeback stores in three uops, loads, stores and
; base ALU ops in two), mixed with data-dependent branches (about half
; mispredict), a bx dispatch, calls and returns, multiplies and divides, so
; flows are in flight, complete out of order and are squashed by mispredicts
; and restarts all the time.  Every flow must commit whole or not at all (the
; ICQ's checks in core.sv, the co-sim register / flags / memory compare in
; top.cc), with each instruction stepped once.
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        li x4, 1500
        addi x20, x0, 0
L:      slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x2, x1, 0x3f0
        add x2, x2, x9
        st.32.pre.h x1, 4(x2)          ; x2 = base + 4
        ld.32.h x8, 0(x2)
        add x20, x20, x8
        andi x7, x1, 1
        b.eq x7, x0, La
        st.16.post.gd x20, 2(x2)       ; x2 = base + 6
        ld.16u.gp x10, -2(x2)
        xor x20, x20, x10
        jal x0, Lb
La:     st.8.pre.gp x2, 3(x2)          ; rd == rs2, x2 = base + 7
        ld.8s.h x10, 0(x2)
        sub x20, x20, x10
Lb:     bx x1, 9, 2
        jal x0, C0
        jal x0, C1
        jal x0, C2
        jal x0, C3
C0:     mul x11, x1, x20
        add x20, x20, x11
        jal x0, Ln
C1:     divu x11, x20, x4
        xor x20, x20, x11
        st.32.h x11, 8(x9)
        jal x0, Ln
C2:     call fn
        add x20, x20, x12
        jal x0, Ln
C3:     andi x11, x1, 0x7f
        sltu x12, x11, x3
        b.ne x12, x0, Ln
        ori x20, x20, 1
Ln:     ld.32.h x13, 8(x9)
        add x20, x20, x13
        addi x3, x3, 1
        b.ne x3, x4, L
        gexit
fn:     slli x12, x1, 3
        st.32.post.h x12, 4(x9)        ; x9 += 4, then back
        addi x9, x9, -4
        ld.32.h x12, 0(x9)
        ret
