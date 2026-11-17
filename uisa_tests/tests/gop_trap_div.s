; expect: guest trap
; divu.32 by zero: the zero-divide trap (gop_eval T = 5) stops the run at the
; divide, which does not execute; flag writers and a long divide are in flight
_start:
        li x1, 1000000
        addi x2, x0, 7
        addi x3, x0, 0
        add.32 x4, x1, x2             ; X and NZVC
        divu.32 x1, x2                ; a real divide in flight (unit)
        cmp.32 x4, x2
        addx.32 x5, x4, x1            ; X reader after the divide
        divu.32 x4, x3                ; zero divisor: stops here
        addi x6, x0, 1
        gexit
