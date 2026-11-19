; expect: guest access fault
; cas.32 writes (DFC for .ga): to a W-protected TTR region it is a guest
; access fault even when the compare would fail (the 68040's CAS is a write
; access); loads of the region are fine.
_start:
        li x1, 0x0000c004             ; DTT0: 0x00, W
        csrw dtt0, x1
        li x1, 0x0100c000             ; DTT1: 0x01
        csrw dtt1, x1
        li x2, 0x40000
        li x3, 0x01000000
        st.32.gd x0, 0(x3)
        addi x4, x0, 9
        cas.32.gd x4, x0, 0(x3)       ; writable: succeeds
        ld.32.gd x5, 0(x3)
        ld.32.gd x6, 0(x2)
        addi x7, x0, 3
        cas.32.gd x7, x5, 0(x2)       ; W: stop (rd unchanged)
        halt 1
