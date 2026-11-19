; expect: guest access fault
; TTR W (write protect): DTT0 maps 0x00 read-only (W), DTT1 0x01 writable.
; Loads from the W region and stores elsewhere are fine; the store to the W
; region is a guest access fault (vector 2 on a 68040; here a stop, with
; nothing of it committed -- top.cc compares memory and registers at the stop).
; TC.E is clear: the TTRs are checked with translation off too.
_start:
        li x1, 0x0000c004             ; DTT0: 0x00, either, W
        csrw dtt0, x1
        li x1, 0x0100c000             ; DTT1: 0x01, either
        csrw dtt1, x1
        li x2, 0x40000
        li x3, 0x01000000
        li x4, 0x31415926
        st.32.h x4, 0(x2)             ; hidden: no TTR
        ld.32.gd x5, 0(x2)
        st.32.gd x5, 0(x3)
        ld.32.gp x6, 0(x2)
        st.8.gp x6, 3(x3)             ; program FC: ITTs (none) -> identity
        ld.32.gd x7, 0(x3)
        st.32.gd x7, 4(x2)            ; W: stop
        halt 1
