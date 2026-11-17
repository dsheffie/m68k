; a guest zero divide on a mispredicted path does not stop the run: the trap is
; taken only when the divide retires.  The divisor is zero exactly when the
; data-dependent bcc is taken, so the divide on its fall-through traps only
; when executed down the wrong path.
_start:
        li x1, 0x2545f491
        addi x3, x0, 400
        addi x9, x0, 0
        li x8, 0x7fffffff
L:      slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x7, x1, 0x200            ; the divisor: bit 9
        btsti.32 x1, 9                ; Z = bit 9 clear
        bcc.eq Lclear
        add x8, x8, x1
        divu.32 x8, x7                ; x7 != 0 on this path
        addi x9, x9, 1
Lclear: addi x3, x3, -1
        b.ne x3, x0, L
        gexit
