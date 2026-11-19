; expect: guest access fault
; A true st.c is exactly the plain store: to a write-protected DTT region it is
; a guest access fault (exec.sv GFAULT_WP), with nothing written; the false
; st.c's before it to the same region take none.
_start:
        li x1, 0x0000c004             ; DTT0: 0x00, S either, W
        csrw dtt0, x1
        li x3, 0x00040000
        li x4, 0x77665544
        probe.w.us.gd x0, 0(x3)       ; u = 0
        st.c.32.gd x4, 0(x3)
        st.c.8.gd x4, 7(x3)
        ld.32.gd x5, 0(x3)
        b.ne x5, x0, fail
        li x6, 0x01000000             ; no TTR (TC.E = 0): a write probe succeeds
        probe.w.us.gd x0, 0(x6)
        b.nu fail
        st.c.32.gd x4, 0(x6)
        ld.32.gd x7, 0(x6)
        b.ne x7, x4, fail
        st.c.32.gd x4, 0(x3)          ; W: the guest access fault
        halt 1
fail:   halt 2
