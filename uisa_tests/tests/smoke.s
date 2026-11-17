; smallest program: a few adds, then gexit
_start:
        addi x1, x0, 5
        addi x2, x0, 7
        add x3, x1, x2
        sub d0, x3, x1
        gexit
