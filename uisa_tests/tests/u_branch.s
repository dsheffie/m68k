; b.u / b.nu (U_BR on the renamed u: exec.sv, cond 6 / 7): taken and not
; taken on pseudo-random u (a write probe of RAM succeeds, of a write-protected
; DTT region fails), so about half of them mispredict; the counts of each
; direction are checked against the bit that chose u.  Also back-to-back
; branches on the same u, a b.u right after the probe that writes it, and a
; probe .ua chain whose result decides the branch.
_start:
        li x1, 0x0100c004             ; DTT0: 0x01, S either, W
        csrw dtt0, x1
        li x2, 0x00040000
        li x3, 0x01000000
        li x1, 0x2545f491
        addi x5, x0, 0
        addi x4, x0, 1000
        addi x20, x0, 0               ; b.u taken
        addi x21, x0, 0               ; b.nu taken
        addi x22, x0, 0               ; bit set (probe fails)
        addi x23, x0, 0               ; .ua chain true
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        add x8, x2, x0
        b.eq x7, x0, P
        add x8, x3, x0
        addi x22, x22, 1
P:      probe.w.us.gd x0, 0(x8)       ; u = !bit
        b.u A
        addi x21, x21, 1
        b.nu B                        ; taken: u still 0
        halt 3
A:      addi x20, x20, 1
        b.nu fail                     ; not taken
B:      andi x9, x1, 2
        add x10, x2, x0
        b.eq x9, x0, Q
        add x10, x3, x0
Q:      probe.r.us.gd x0, 0(x8)       ; reads succeed: u = 1
        probe.w.ua.gd x0, 0(x10)      ; && !bit1
        probe.w.ua.gd x0, 0(x8)       ; && !bit0
        b.nu N
        addi x23, x23, 1
N:      addi x5, x5, 1
        b.ne x5, x4, L
        add x11, x20, x21
        b.ne x11, x4, fail
        add x11, x20, x22
        b.ne x11, x4, fail
        gexit
fail:   halt 1
