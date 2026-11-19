; u is restored on a mispredict (core.sv: the u RAT and free list copy their
; retired state, as X's): a probe sets u, then a mispredicted branch skips a
; second probe that would set the opposite u; down the wrong path that probe
; writes a newer u version, which must not be the one the reader after the
; join sees.  The reader is b.u and a ld.c of a nonzero RAM word (rd = 0 when
; u is false), and the committed u is compared by the co-sim every retirement.
_start:
        li x1, 0x0100c004             ; DTT0: 0x01, S either, W
        csrw dtt0, x1
        li x2, 0x00040000             ; RAM: a write probe succeeds
        li x3, 0x01000000             ; W: a write probe fails
        li x12, 0x00048000
        li x13, 0x2468ace0
        st.32.gd x13, 0(x12)
        li x1, 0x2545f491
        addi x5, x0, 0
        addi x4, x0, 1000
        addi x20, x0, 0               ; u true at the join
        addi x21, x0, 0               ; ... computed from the bits
        addi x22, x0, 0               ; ld.c sum
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1                ; b1: the first probe fails
        andi x8, x1, 2                ; b2: skip the second probe
        add x10, x2, x0
        add x11, x3, x0
        b.eq x7, x0, P
        add x10, x3, x0
        add x11, x2, x0
P:      probe.w.us.gd x0, 0(x10)      ; u = !b1
        b.ne x8, x0, J                ; mispredicted about half the time
        probe.w.us.gd x0, 0(x11)      ; u = b1
J:      ld.c.32.gd x14, 0(x12)
        add x22, x22, x14
        b.nu N
        addi x20, x20, 1
N:      xor x15, x7, x0
        b.eq x8, x0, K                ; second probe ran: u = b1
        xori x15, x15, 1              ; skipped: u = !b1
K:      add x21, x21, x15
        addi x5, x5, 1
        b.ne x5, x4, L
        b.ne x20, x21, fail
        gexit
fail:   halt 1
