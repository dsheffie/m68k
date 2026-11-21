; W3: walked probes of tables the program writes as it goes, with TC.E = 1:
; through DTT0 (region 0x00: guest stores, cached) and hidden-space stores
; (st.32.h, physical).  Each probe must see every store before it: the l1d
; starts the walk only once retired stores have reached the L1D, and the L2
; probes the L1D's copy of a table line out before the walker reads it.  A
; loop rewrites the page descriptor and probes it at once, 24 times; then
; the pointer is invalidated and the root redirected.  Descriptors read back
; after probes are unchanged (a probe writes no U / M).
_start:
        li x1, 0x0000c020             ; DTT0: 0x00, S either, CM 01
        csrw dtt0, x1
        li x1, 0xa0000
        csrw urp, x1
        csrw srp, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0xa00c0                ; root[0x30]: VA 0x60000000
        li x3, 0x000a1003
        st.32.gd x3, 0(x2)
        li x2, 0xa1000                ; pointer[0]
        li x3, 0x000a2003
        st.32.h x3, 0(x2)
        li x9, 0xa2000                ; page[0]
        li x3, 0x00400001
        st.32.gd x3, 0(x9)
        li x4, 0x60000000
        probe.r.us.gd x10, 0(x4)
        li x20, 0x00400001
        b.ne x10, x20, fail
        b.nu fail
        li x3, 0x00500005             ; now W
        st.32.gd x3, 0(x9)
        probe.w.us.gd x11, 0(x4)
        b.ne x11, x3, fail
        b.u fail
        addi x5, x0, 24
        li x6, 0x00600001
        li x7, 0x1020                 ; (no U / M bits: not in the MMUSR)
Lloop:  st.32.h x6, 0(x9)
        probe.r.us.gd x8, 0(x4)
        b.ne x8, x6, fail
        add x6, x6, x7
        addi x5, x5, -1
        b.ne x5, x0, Lloop
        ld.32.gd x12, 0(x9)           ; unchanged by the probes
        ld.32.h x13, 0(x2)
        li x2, 0xa00c0
        ld.32.gd x14, 0(x2)
        ; the pointer invalid, then the root to another pointer table
        li x2, 0xa1000
        st.32.gd x0, 0(x2)
        probe.r.us.gd x15, 0(x4)
        b.ne x15, x0, fail
        b.u fail
        li x2, 0xa1200
        li x3, 0x000a2003
        st.32.h x3, 0(x2)
        li x2, 0xa00c0
        li x3, 0x000a1203
        st.32.gd x3, 0(x2)
        sub x6, x6, x7                ; the last page descriptor written
        probe.r.us.gd x16, 0(x4)      ; (u: the loop's values have S set by now)
        b.ne x16, x6, fail
        gexit
fail:   halt 2
