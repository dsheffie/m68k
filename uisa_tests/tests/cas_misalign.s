; expect: misaligned access
; cas.32 to an address that is not a multiple of 4 stops the run
_start:
        li x2, 0x40000
        addi x3, x0, 5
        cas.32.h x3, x0, 2(x2)
        gexit
