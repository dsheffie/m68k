; call/ret nesting to the full depth (4), repeated, with work at each level
_start:
        addi x20, x0, 0
        addi x21, x0, 5
Lrep:   call f1
        addi x20, x20, 1
        b.ne x20, x21, Lrep
        call leaf
        call leaf
        gexit
f1:     addi x1, x1, 1
        call f2
        addi x1, x1, 1000
        ret
f2:     addi x2, x2, 2
        call f3
        add x2, x2, x1
        ret
f3:     addi x3, x3, 3
        call f4
        mul x3, x3, x2
        ret
f4:     addi x4, x4, 4                ; depth 4: the stack is full here
        sub d0, x4, x3
        ret
leaf:   addi x5, x5, 1
        ret
