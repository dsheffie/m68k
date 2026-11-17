; expect: mfault: return stack overflow
; a fifth nested call overflows the 4-deep return stack: the run stops at it
_start:
        call f1
        gexit
f1:     call f2
        ret
f2:     call f3
        ret
f3:     call f4
        ret
f4:     addi x1, x0, 4
        call f5                       ; the fifth: overflow
        ret
f5:     ret
