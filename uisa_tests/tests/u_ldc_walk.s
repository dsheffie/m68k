; expect: guest MMU: table walk not implemented
; A true ld.c is exactly the plain load: of an address no TTR matches with
; TC.E = 1 (DTT0 is supervisor only, the program user mode) it takes the walk
; stop (exec.sv w_g_fault), as ld.32.gd would; the false one before it does not.
_start:
        li x1, 0x4000a000             ; DTT0: 0x40, supervisor only
        csrw dtt0, x1
        li x1, 0x0000c004             ; DTT1: 0x00, S either, W
        csrw dtt1, x1
        li x2, 0x40000000
        li x3, 0x00040000
        li x1, 0x8000
        csrw tc, x1
        probe.w.us.gd x0, 0(x3)       ; u = 0
        ld.c.32.gd x11, 0(x2)         ; no stop
        probe.r.us.gd x0, 0(x3)       ; u = 1
        b.nu fail
        ld.c.32.gd x12, 0(x2)         ; the walk stop
        halt 1
fail:   halt 2
