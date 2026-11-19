; expect: guest MMU: table walk not implemented
; .ga takes its function code, supervisor bit included, from SFC for loads and
; DFC for stores (and cas), whatever gsr says: DTT0 user data only over 0x00,
; DTT1 supervisor only over 0x01, ITT0 user only over 0x02.  Ends with a store
; whose DFC (user data) does not match the supervisor-only region.
_start:
        li x1, 0x00008000
        csrw dtt0, x1
        li x1, 0x0100a000
        csrw dtt1, x1
        li x1, 0x02008000
        csrw itt0, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x40000
        li x3, 0x01000040
        li x4, 0x02000080
        li gsr, 0x2000                ; supervisor: .ga ignores it
        addi x5, x0, 1
        csrw sfc, x5                  ; user data
        addi x5, x0, 5
        csrw dfc, x5                  ; supervisor data
        ld.32.ga x6, 0(x2)            ; SFC 1: DTT0
        st.32.ga x6, 0(x3)            ; DFC 5: DTT1 (SFC would not match)
        addi x5, x0, 2
        csrw sfc, x5                  ; user program: ITT0
        ld.32.ga x7, 0(x4)
        addi x5, x0, 5
        csrw sfc, x5
        ld.32.ga x8, 0(x3)
        li x9, 0x77
        cas.32.ga x9, x6, 4(x3)       ; cas: DFC (5): DTT1
        addi x5, x0, 1
        csrw dfc, x5                  ; user data
        st.32.ga x8, 0(x2)            ; DTT0: fine
        st.32.ga x8, 0(x3)            ; DTT1 is supervisor only: stop
        halt 1
