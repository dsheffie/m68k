; expect: misaligned access
_start:
        li x1, 0x20000
        ld.32.h x2, 0(x1)
        ld.16u.h x3, 2(x1)
        ld.32.h x4, 2(x1)             ; misaligned word
        gexit
