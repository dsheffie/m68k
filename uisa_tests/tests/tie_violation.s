; expect: illegal instruction
; a two-address guest op (merge form) must name its rd in rs1 too: add.8 with
; rd = d0 and rs1 = d2 is a tie violation, decoded as illegal
_start:
        addi x1, x0, 3
        add.8 d0, d1
        jal x0, Lbad
Lbad:   gexit                         ; overwritten below
.data 0x100c
.word 0x4a08a100
