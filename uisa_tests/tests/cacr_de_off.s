; pin: --crack
; (crack pinned to 0: with DE off every guest access is uncached, so cracked
; into flows they would trap -- uop.vh in_flow, icq_flow_unc_*.s)
; CACR.DE off: every guest data access is uncached, whatever its CM -- a DTT
; that maps the test device cachable (CM 01) still reads it exactly once per
; load, and RAM reached through guest space stays correct (stores after
; retirement, loads at the non-speculative point).  Then DE back on, RAM only.
_start:
        li x1, 0x80000000
        csrc cacr, x1                 ; DE off
        li x1, 0x5000c020             ; DTT0: 0x50, CM 01 (cachable, but DE is off)
        csrw dtt0, x1
        li x9, 0x50f00000
        li x2, 0x40000
        addi x3, x0, 0
        addi x4, x0, 64
L:      ld.32.gd x10, 0(x9)           ; TICK
        addi x5, x3, 1
        b.ne x10, x5, fail
        slli x6, x3, 2
        add x6, x6, x2
        st.32.gd x10, 0(x6)
        ld.32.gd x7, 0(x6)
        b.ne x7, x10, fail
        st.8.gp x3, 1(x6)
        ld.32.gd x8, 0(x6)
        addi x3, x3, 1
        b.ne x3, x4, L
        ld.32.gd x11, 4(x9)           ; COUNT = 64
        b.ne x11, x4, fail
        li x1, 0x80000000
        csrs cacr, x1                 ; DE on: RAM only now
        addi x3, x0, 0
L2:     slli x6, x3, 2
        add x6, x6, x2
        ld.32.gd x7, 0(x6)
        addi x7, x7, 7
        st.32.gd x7, 0(x6)
        addi x3, x3, 1
        b.ne x3, x4, L2
        gexit
fail:   halt 1
