; TC.E = 0: an access no TTR matches is PA = VA (q800sim cpu.cc mmu_translate,
; the 68040 with translation off; default CM write-through, cached as copyback
; here).  Guest accesses across the address space, with and without TTRs
; enabled; a W-protected DTT region read (never written) and an S-field
; mismatch (user-only TTR, supervisor access) that falls back to identity.
_start:
        li x1, 0x20008004             ; DTT0: 0x20, user only, W
        csrw dtt0, x1
        li x2, 0x40000
        li x3, 0x20000100
        li x4, 0x7f000000
        li x5, 0x0badf00d
        st.32.gd x5, 0(x2)
        st.32.gp x5, 4(x4)
        ld.32.gd x6, 4(x4)
        ld.32.gp x7, 0(x2)
        ld.32.gd x8, 0(x3)            ; W region, read: fine
        li gsr, 0x2000                ; supervisor: DTT0 (user only) no longer matches
        st.32.gd x5, 0(x3)            ; identity (TC.E = 0), so not write-protected
        ld.32.gd x9, 0(x3)
        addi x10, x0, 5
        csrw dfc, x10
        st.32.ga x6, 8(x3)
        ld.32.h x11, 8(x3)
        gexit
