; expect: guest MMU: table walk not implemented
; TTR S field: DTT0 user only over 0x00, DTT1 supervisor only over 0x01, TC.E.
; The guest privilege is gsr's S bit (bit 13), changed here by plain ALU writes
; to gsr (serializing, decode_uisa.sv), each followed at once by the access that
; depends on it.  Ends with a supervisor access to the user-only region.
_start:
        li x1, 0x00008000             ; DTT0: 0x00, user only
        csrw dtt0, x1
        li x1, 0x0100a000             ; DTT1: 0x01, supervisor only
        csrw dtt1, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x40000
        li x3, 0x01000040
        addi x9, x0, 0
        addi x10, x0, 20
L:      addi gsr, x0, 0               ; user
        st.32.gd x9, 0(x2)
        ld.32.gd x4, 0(x2)
        lui gsr, 2                    ; supervisor (0x2000)
        st.32.gd x4, 0(x3)
        ld.32.gd x5, 0(x3)
        b.ne x5, x9, fail
        addi x9, x9, 1
        b.ne x9, x10, L
        ld.32.gd x6, 0(x2)            ; supervisor, user-only region: no match: stop
fail:   halt 1
