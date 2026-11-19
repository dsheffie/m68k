; A conditional access must wait for the probe that writes its u, however
; slow that probe's address is: here the probe's address comes out of a divide
; (uni_divider, many cycles), while the ld.c / st.c addresses are ready at
; once.  Several fast true probes before it fill u's other versions with 1, so
; a ld.c that issued on an old version would read the RAM word (nonzero)
; instead of 0, and a st.c would store -- the co-sim catches either (rd, then
; memory).  The divide picks RAM (probe succeeds) or a write-protected DTT
; region (fails) from a pseudo-random bit.
_start:
        li x1, 0x0100c004             ; DTT0: 0x01, S either, W
        csrw dtt0, x1
        li x2, 0x00040000
        li x3, 0x01000000
        li x12, 0x00048000            ; ld.c / st.c target
        li x13, 0x13579bdf
        st.32.gd x13, 0(x12)
        addi x14, x0, 7
        li x15, 0x00118000            ; 7 * 0x28000 (0x00028000: RAM, no TTR)
        li x16, 0x07000000            ; 7 * 0x01000000 (the W region)
        li x1, 0x2545f491
        addi x5, x0, 0
        addi x4, x0, 300
        addi x20, x0, 0
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        add x8, x15, x0
        b.eq x7, x0, P
        add x8, x16, x0
P:      divu x9, x8, x14              ; slow: the probe's address
        probe.r.us.gd x0, 0(x2)       ; u = 1 (versions fill with 1)
        probe.r.us.gd x0, 4(x2)
        probe.r.us.gd x0, 8(x2)
        probe.w.us.gd x0, 0(x9)       ; u = !bit, once the divide is done
        ld.c.32.gd x10, 0(x12)        ; ready at once: must wait for u
        st.c.32.gd x5, 4(x12)
        add x20, x20, x10
        addi x5, x5, 1
        b.ne x5, x4, L
        ld.32.gd x11, 4(x12)
        gexit
fail:   halt 1
