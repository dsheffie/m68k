; ld.c on the side-effect test device (uisa_iss.hh testdev, 0x50f00000): a
; false ld.c makes no bus access (COUNT and TICK unchanged), a true one
; exactly one.  The full guarded millicode sequence -- probe.r.us, probe.*.ua,
; ld.c, ld.c, b.nu fault -- with the second probe failing (a write probe of a
; write-protected DTT region) on a pseudo-random half of the iterations, under
; data-dependent branches.  DTT0 maps 0x50 noncachable (CM 10): every .gd
; access to the device is uncached; hidden-space accesses to it are uncached
; too.  Only conditional and hidden-space accesses touch the device, so the
; test also runs under --crack (neither is ever a trapping flow).
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, S either, CM 10
        csrw dtt0, x1
        li x1, 0x0100c004             ; DTT1: 0x01, S either, W
        csrw dtt1, x1
        li x9, 0x50f00000             ; TICK +0, COUNT +4, FIFO +8, ID +12
        li x3, 0x01000000             ; the W region
        li x25, 0xf1f00000            ; FIFO's first value
        li x1, 0x2545f491
        addi x5, x0, 0
        addi x4, x0, 200
        addi x20, x0, 0               ; side-effecting reads so far
        addi x21, x0, 0               ; TICK reads so far
        addi x22, x0, 0               ; FIFO pops so far
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        add x8, x9, x0
        b.eq x7, x0, P
        add x8, x3, x0                ; the second probe fails
P:      probe.r.us.gd x10, 0(x9)      ; TICK: ok
        probe.w.ua.gd x11, 8(x8)      ; FIFO: ok; the W region: fails
        ld.c.32.gd x12, 0(x9)         ; TICK, or nothing
        ld.c.32.gd x13, 8(x9)         ; FIFO, or nothing
        b.nu F
        addi x21, x21, 1
        b.ne x12, x21, fail
        add x14, x25, x22
        b.ne x13, x14, fail
        addi x22, x22, 1
        addi x20, x20, 2
        jal x0, C
F:      or x14, x12, x13              ; a false ld.c: rd = 0, no access
        b.ne x14, x0, fail
C:      ld.32.h x15, 4(x9)            ; COUNT (hidden: uncached, no side effect)
        b.ne x15, x20, fail
        andi x7, x1, 6
        b.ne x7, x0, D
        ; now and then a hidden-space ld.c (both ways) and a halfword one
        ld.c.16u.h x16, 2(x9)         ; TICK's low half when u
        b.u H
        b.ne x16, x0, fail
        jal x0, D
H:      addi x21, x21, 1
        addi x20, x20, 1
        zext16 x17, x21
        b.ne x16, x17, fail
D:      addi x5, x5, 1
        b.ne x5, x4, L
        ld.32.h x15, 4(x9)
        b.ne x15, x20, fail
        ; st.c to ID resets the device only when u
        probe.w.us.gd x0, 0(x3)       ; u = 0
        st.c.32.gd x0, 12(x9)         ; no reset
        ld.32.h x15, 4(x9)
        b.ne x15, x20, fail
        probe.w.us.gd x0, 12(x9)      ; u = 1
        st.c.32.gd x0, 12(x9)         ; reset (after retirement: uncached)
        ld.32.h x15, 4(x9)
        b.ne x15, x0, fail
        ld.c.32.gd x16, 0(x9)         ; TICK: 1
        addi x17, x0, 1
        b.ne x16, x17, fail
        gexit
fail:   halt 1
