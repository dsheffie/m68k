; rdg / wrg with run-time indices: all 18 guest registers (32-49: D0-D7, A0-A7,
; gpc, gsr); 18-31 is a millicode fault (greg_ovf, greg_ovf_rd)
_start:
        addi x1, x0, 0                ; i
        addi x2, x0, 18
        li x3, 0x01010101
Lw:     mul x4, x1, x3
        xor x4, x4, x1
        wrg x1, x4                    ; g[i] = i * 0x01010101 ^ i
        addi x1, x1, 1
        b.ne x1, x2, Lw
        addi x1, x0, 0
        addi x5, x0, 0
Lr:     rdg x6, x1                    ; sum g[i]
        add x5, x5, x6
        addi x7, x1, 32               ; index wraps: & 31
        rdg x8, x7
        xor x5, x5, x8
        addi x1, x1, 1
        b.ne x1, x2, Lr
        ; back to back, with dependences through the guest registers
        addi x9, x0, 3
        wrg x9, x5
        rdg x10, x9
        addi x10, x10, 1
        wrg x9, x10
        rdg x11, x9
        rdg x0, x9                    ; rd = x0
        add d7, d3, x11
        gexit
