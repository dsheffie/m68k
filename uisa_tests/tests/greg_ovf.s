; expect: mfault: rdg/wrg index out of range
; wrg with index 18: not a guest register (rdg/wrg reach only 0-17), so the run
; stops at the wrg and writes nothing
_start:
        addi x1, x0, 17
        addi x2, x0, 0x55
        wrg x1, x2                    ; g[17] = gsr: fine
        addi x1, x0, 18
        wrg x1, x2                    ; stops here
        gexit
