; expect: uncached access in a flow (millicode assist)
; args: --crack 4
; pin: --crack
; A plain store cracked into two uops (CRACK_ST: tmp = rs1 + imm; store (tmp))
; to an uncached guest region traps (uop.vh in_flow): no store-buffer entry,
; nothing reaches the bus.  The store is to the test device's ID register
; (a reset); the TICK reads before it must survive (top.cc's device compare).
; Hidden-space stores in flows to the device are fine (testdev_crack.s).
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, CM 10
        csrw dtt0, x1
        li x9, 0x50f00000
        ld.32.gd x10, 0(x9)           ; TICK = 1
        ld.32.gd x10, 0(x9)           ; TICK = 2
        st.32.gd x0, 12(x9)           ; ID, uop 2: the trap, no reset
        halt 1
