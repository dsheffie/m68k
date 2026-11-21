; TC.E = 1: a probe that a TTR matches gives its MMUSR as with TC.E = 0 (u_probe_mmusr.s);
; one no TTR matches walks the tables (W3: the l1d's walker, mmu040.sv; the
; ISS's q800sim walk).  URP is 0, so the root descriptor (0x40, below the
; image) is 0: invalid, MMUSR 0, u = 0.  (Before W3 it was the walk stop.)
; Earlier ld.c's with u false to the unmapped address take no stop.
; Tables that translate: mmu_walk*.s.
_start:
        li x1, 0x0000c000             ; DTT0: 0x00, S either
        csrw dtt0, x1
        li x1, 0x8000
        csrw tc, x1                   ; TC.E
        li x2, 0x00040000
        li x3, 0x20000000             ; no TTR: needs the walker
        probe.r.us.gd x10, 4(x2)
        li x20, 0x00040003
        b.ne x10, x20, fail
        b.nu fail
        probe.w.us.gd x11, 0(x2)      ; DTT0 not W: ok
        b.nu fail
        addi x12, x0, 77
        probe.w.us.ga x0, 0(x2)       ; DFC 0 (user only TTR S-field irrelevant: either)
        b.nu fail
        ; u = 1 still: make it 0 with a failing probe on a W region
        li x1, 0x0100c004             ; DTT1: 0x01, W
        csrw dtt1, x1
        li x4, 0x01000000
        probe.w.us.gd x13, 0(x4)
        b.u fail
        ld.c.32.gd x12, 0(x3)         ; u false: no access, no walk stop
        st.c.32.gd x12, 0(x3)
        b.ne x12, x0, fail
        probe.r.us.gd x14, 0(x3)      ; the walk: an invalid root descriptor
        b.ne x14, x0, fail
        b.u fail
        gexit
fail:   halt 2
