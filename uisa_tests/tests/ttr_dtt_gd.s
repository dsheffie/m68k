; expect: guest MMU: table walk not implemented
; the reverse of ttr_itt_gp.s: DTT1 maps 0x00 and no ITT is enabled; .gd loads
; and stores work, the first .gp load stops.
_start:
        li x1, 0x0000c000
        csrw dtt1, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x40000
        li x3, 0x5a5a1234
        st.32.gd x3, 0(x2)
        ld.32.gd x4, 0(x2)
        addi x7, x0, 2
        csrw sfc, x7                  ; .ga with SFC 2 (user program): ITT: would stop
        addi x7, x0, 1
        csrw sfc, x7                  ; SFC 1 (user data): DTT
        ld.32.ga x8, 0(x2)
        ld.32.gp x9, 0(x2)            ; program FC: no ITT: stop
        halt 1
