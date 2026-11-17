; expect: misaligned access
; args: --crack 1
; icq_wb3_fault_pre.s for st.N.post: tmp = rs1 + imm; the store (rs1); rd = tmp.
; The base is misaligned, the add of uop 1 completes and the store, uop 2,
; faults: the base keeps its old value, nothing is stored.
_start:
        li x1, 0x9e3779b9
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 200
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0x3f0
        add x2, x2, x9
        st.32.post.h x1, 8(x2)
        st.16.pre.gd x1, 2(x2)
        ld.16u.h x8, 0(x2)
        andi x7, x1, 4
        b.eq x7, x0, L2
        st.16.post.gp x8, -10(x2)
L2:     addi x3, x3, 1
        b.ne x3, x4, L
        andi x2, x1, 0x3f0
        add x2, x2, x9
        addi x2, x2, 2                ; misaligned for a word
        st.32.post.h x1, 4(x2)
        addi x2, x2, 1                ; not reached
        gexit
