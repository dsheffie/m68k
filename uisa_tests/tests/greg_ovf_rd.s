; expect: mfault: rdg/wrg index out of range
; rdg with index 31 (the top of the reserved range) stops the run
_start:
        addi x1, x0, 31
        rdg x3, x1                    ; stops here
        gexit
