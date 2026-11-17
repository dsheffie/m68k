; expect: guest trap
; divs.16.nf by a divisor whose low half is zero: a .nf divide still traps,
; and only the low 16 bits of rs2 count (0x10000 is a zero divisor)
_start:
        li x1, 0x12345678
        li x2, 0x10003
        li x3, 0x10000
        divs.16 x1, x2                ; fine: 0x10003 is 3 at 16 bits
        sub.32 x7, x1, x2
        divs.16.nf x1, x3             ; traps
        addi x6, x0, 1
        gexit
