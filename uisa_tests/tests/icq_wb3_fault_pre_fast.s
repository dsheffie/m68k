; expect: misaligned access
; args: --crack 1
; icq_wb3_fault_pre with the race the other way round.  There, an older divu
; holds the ROB head, so the store's fault is known before uop 1 (tmp = rs1 +
; imm) reaches the head, and a readiness check that looked only at the head uop
; would still pass.  Here nothing older is slow: uop 1 is complete at
; the head several cycles before the store's misaligned fault returns, so only
; the ICQ's wait for the whole instruction keeps uop 1 from committing (top.cc
; reports a partial commit; a mutant whose readiness looks only at the head
; uop fails this test and passes icq_wb3_fault_pre).
_start:
        li x1, 0x2545f491             ; xorshift state
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 300
        li x5, 0x11223344
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0x3f0            ; a base in the 1KB buffer, 16-aligned
        add x2, x2, x9
        st.32.pre.h x1, 4(x2)         ; x2 += 4
        st.16.post.gd x5, 2(x2)       ; x2 += 2
        andi x7, x1, 2
        b.eq x7, x0, L2
        st.8.pre.gp x2, 1(x2)         ; rd == rs2: stores the old base
        st.8.post.h x1, -1(x2)
L2:     ld.32.h x8, -6(x2)
        add x5, x5, x8
        andi x7, x1, 8
        b.ne x7, x0, L3
        st.16.post.gd x5, 4(x2)
L3:     addi x3, x3, 1
        b.ne x3, x4, L
        ; the faulting one: the store's address is x2 + 2, x2 4-aligned
        andi x2, x1, 0x3f0
        add x2, x2, x9
        li x5, 0x5a5a5a5a             ; store data ready early: nothing older stalls the head
        st.32.pre.h x5, 2(x2)
        addi x2, x2, 1                ; not reached
        gexit
