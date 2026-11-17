; expect: misaligned access
; args: --crack 1
; the ICQ (core.sv): a fault on a uop that is not its instruction's first.  With
; CRACK_WB3 (decode_uisa.sv) a writeback store is three uops -- tmp = rs1 + imm;
; the store (tmp); rd = tmp -- so a misaligned st.32.pre faults on uop 2, after
; uop 1 completed its write.  Nothing of the instruction may commit: no store,
; the base not written back, not even the temporary (top.cc stops the run
; with no part of an instruction committed and checks every register and all
; of memory against the ISS), and the stop is at the instruction's pc.  Before
; it, 300 iterations of committed flows (every size, .pre and .post, rd == rs2)
; under data-dependent branches, so the fault meets a busy machine.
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
        divu x5, x5, x4               ; a slow store-data source
        st.32.pre.h x5, 2(x2)
        addi x2, x2, 1                ; not reached
        gexit
