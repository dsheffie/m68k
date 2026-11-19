; A false ld.c / st.c takes no translation stop: TC.E = 1, and 0x40 is mapped
; by a supervisor-only DTT, so this user-mode program's plain .gd access there
; would need the table walker (the walk stop, u_ldc_walk.s); a false ld.c of
; it writes rd = 0 and goes on, a false st.c stores nothing.  A false st.c to
; a write-protected DTT region takes no guest access fault (a true one does:
; u_stc_wp.s), and nothing is written there.  u is cleared by a write probe of
; the write-protected region (probes there do not walk).
_start:
        li x1, 0x4000a000             ; DTT0: 0x40, supervisor only
        csrw dtt0, x1
        li x1, 0x0000c004             ; DTT1: 0x00, S either, W
        csrw dtt1, x1
        li x2, 0x40000000
        li x3, 0x00040000             ; in the W region
        li x4, 0x5a5a5a5a
        st.32.h x4, 0(x3)             ; hidden: no TTR, no TC
        li x1, 0x8000
        csrw tc, x1                   ; TC.E
        probe.w.us.gd x10, 0(x3)      ; W: u = 0
        b.u fail
        li x20, 0x00040007
        b.ne x10, x20, fail
        addi x11, x0, 99
        ld.c.32.gd x11, 0(x2)         ; would walk: no stop, rd = 0
        b.ne x11, x0, fail
        ld.c.8s.gd x12, 1(x2)
        st.c.32.gd x4, 4(x2)          ; would walk
        st.c.32.gd x0, 0(x3)          ; would be write-protected
        st.c.16.gd x0, 2(x3)
        ld.32.gd x13, 0(x3)           ; DTT1: readable
        b.ne x13, x4, fail
        ; u = 1, then ld.c of the W region (reading is fine)
        probe.r.us.gd x14, 0(x3)
        b.nu fail
        ld.c.32.gd x15, 0(x3)
        b.ne x15, x4, fail
        gexit
fail:   halt 1
