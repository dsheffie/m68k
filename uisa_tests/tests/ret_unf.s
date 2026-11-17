; expect: mfault: return stack underflow
_start:
        call f1
        addi x1, x0, 1
        ret                           ; nothing on the stack
f1:     ret
