; expect: guest access fault
; args: --crack 1
; a writeback store to a W-protected TTR region as CRACK_WB3's three uops
; (tmp = rs1 + imm; the store; rd = tmp): the store, uop 2, faults after uop 1
; completed; the flow is discarded -- no store, no base writeback (top.cc stops
; with no part of an instruction committed).  Before it, writeback stores to
; the writable region in a loop.
_start:
        li x1, 0x0000c004             ; DTT0: 0x00, W
        csrw dtt0, x1
        li x1, 0x0100c000             ; DTT1: 0x01
        csrw dtt1, x1
        li x2, 0x01000400
        addi x3, x0, 0
        addi x4, x0, 50
L:      st.32.pre.gd x3, -4(x2)
        st.16.post.gd x3, 4(x2)
        addi x3, x3, 1
        b.ne x3, x4, L
        li x5, 0x40000
        st.32.pre.gd x3, -4(x5)       ; W: stop, x5 unchanged
        halt 1
