; ld.c.N / st.c.N on RAM (exec.sv t_mem_kill; uisa_iss.hh cond_off): with u
; true exactly the plain access, with u false no access at all -- a load
; writes rd = 0, a store writes nothing -- and no misalignment stop either.
; u comes from probes: TC.E = 0 with no TTR succeeds, a write probe of a
; write-protected DTT region fails.  Loops alternate u so each op runs both
; ways, under data-dependent (often mispredicted) branches.
_start:
        li x1, 0x0100c004             ; DTT0: 0x01, S either, W
        csrw dtt0, x1
        li x2, 0x00040000             ; RAM, untranslated
        li x3, 0x01000000             ; the W region (probe.w fails there)
        li x4, 0x8899aabb
        st.32.gd x4, 0(x2)
        li x4, 0xf00dcafe
        st.32.gd x4, 4(x2)
        ; u true: each size and sign
        probe.r.us.gd x0, 0(x2)
        b.nu fail
        ld.c.8u.gd x10, 1(x2)
        ld.c.8s.gd x11, 1(x2)
        ld.c.16u.gd x12, 2(x2)
        ld.c.16s.gd x13, 2(x2)
        ld.c.32.gd x14, 4(x2)
        addi x20, x0, 0x99
        b.ne x10, x20, fail
        li x20, 0xffffff99
        b.ne x11, x20, fail
        li x20, 0xaabb
        b.ne x12, x20, fail
        li x20, 0xffffaabb
        b.ne x13, x20, fail
        li x20, 0xf00dcafe
        b.ne x14, x20, fail
        ; u false: rd = 0 for each, even misaligned
        probe.w.us.gd x0, 0(x3)
        b.u fail
        ld.c.8u.gd x10, 1(x2)
        ld.c.8s.gp x11, 1(x2)
        ld.c.16u.ga x12, 3(x2)        ; misaligned: no stop
        ld.c.16s.h x13, 2(x2)
        ld.c.32.gd x14, 6(x2)         ; misaligned: no stop
        or x15, x10, x11
        or x15, x15, x12
        or x15, x15, x13
        or x15, x15, x14
        b.ne x15, x0, fail
        ; st.c false: nothing written (misaligned too)
        li x5, 0x12345678
        st.c.32.gd x5, 8(x2)
        st.c.16.h x5, 12(x2)
        st.c.8.gp x5, 13(x2)
        st.c.32.ga x5, 6(x2)
        ld.32.gd x16, 8(x2)
        ld.32.h x17, 12(x2)
        or x16, x16, x17
        b.ne x16, x0, fail
        ; st.c true
        probe.r.us.gd x0, 0(x3)       ; a read of the W region succeeds
        b.nu fail
        st.c.32.gd x5, 8(x2)
        st.c.16.h x5, 12(x2)
        st.c.8.gp x5, 15(x2)
        ld.32.gd x16, 8(x2)
        b.ne x16, x5, fail
        ld.32.h x17, 12(x2)
        li x20, 0x56780078
        b.ne x17, x20, fail
        ; a loop: u from a pseudo-random bit, then guarded loads and stores
        li x1, 0x2545f491
        addi x6, x0, 0
        addi x7, x0, 300
        addi x8, x0, 0                ; sum of ld.c values
        addi x9, x0, 0                ; true count
        li x18, 0x00041000            ; a table the st.c's fill
L:      slli x19, x1, 13
        xor x1, x1, x19
        srli x19, x1, 17
        xor x1, x1, x19
        slli x19, x1, 5
        xor x1, x1, x19
        andi x19, x1, 1
        add x21, x3, x0
        b.ne x19, x0, T
        add x21, x2, x0               ; RAM: probe.w ok
T:      probe.w.us.gd x22, 0(x21)     ; u = !bit
        andi x23, x6, 63
        slli x23, x23, 2
        add x23, x23, x18
        ld.c.32.gd x24, 0(x23)        ; the old table word, or 0
        add x8, x8, x24
        st.c.32.gd x1, 0(x23)
        b.nu N
        addi x9, x9, 1
N:      addi x6, x6, 1
        b.ne x6, x7, L
        ld.32.gd x25, 0(x18)
        gexit
fail:   halt 1
