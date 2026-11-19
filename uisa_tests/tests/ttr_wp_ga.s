; expect: guest access fault
; W through .ga: DTT0 supervisor only and W over 0x00, DTT1 user only and
; writable over 0x00 too.  A user-DFC store matches DTT1 (fine); a supervisor-DFC
; store matches DTT0: write-protected.
_start:
        li x1, 0x0000a004             ; DTT0: 0x00, supervisor, W
        csrw dtt0, x1
        li x1, 0x00008000             ; DTT1: 0x00, user
        csrw dtt1, x1
        li x2, 0x40000
        addi x3, x0, 1
        csrw dfc, x3
        csrw sfc, x3
        li x4, 0x1234
        st.32.ga x4, 0(x2)            ; DFC 1: DTT1
        addi x3, x0, 5
        csrw sfc, x3
        ld.32.ga x5, 0(x2)            ; SFC 5: DTT0, a read
        csrw dfc, x3
        st.32.ga x5, 4(x2)            ; DFC 5: DTT0, W: stop
        halt 1
