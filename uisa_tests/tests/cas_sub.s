; expect: illegal instruction
; cas.8 / cas.16 need a sub-word compare in the l1d: not implemented, illegal
_start:
        li x2, 0x40000
        cas.32.h x3, x0, 0(x2)
        cas.16.h x3, x0, 0(x2)
        gexit
