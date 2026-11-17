; branch prediction: a call/ret-heavy loop (two call sites of one function,
; nesting to depth 3), and jal-link / jalr "calls" that return through a
; register (ordinary jal / jalr, BTB uncond / indirect entries)
_start:
        addi x20, x0, 0
        addi x21, x0, 0               ; i
        addi x22, x0, 300
Lloop:  call fa
        add x20, x20, x13
        andi x5, x21, 3
        b.ne x5, x0, Lskip
        call fb                       ; a second call site, every 4th iteration
        xor x20, x20, x13
Lskip:  jal x31, lf                   ; link through x31
        add x20, x20, x14
        la x6, lg
        jalr x30, x6, 0               ; computed, links through x30
        sub x20, x20, x15
        addi x21, x21, 1
        b.ne x21, x22, Lloop
        add d0, x20, x0
        gexit
fa:     addi x13, x21, 7
        call fb
        ret
fb:     slli x13, x13, 1
        call fc
        ret
fc:     xori x13, x13, 0x33
        ret
lf:     addi x14, x21, 11
        jalr x0, x31, 0
lg:     mul x15, x21, x21
        jalr x0, x30, 0
