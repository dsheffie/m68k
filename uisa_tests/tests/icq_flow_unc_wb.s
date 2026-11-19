; expect: uncached access in a flow (millicode assist)
; pin: --crack --fold-uisa
; (--fold-uisa pinned off, S7: folded, the writeback store is one uop, not a
; flow, and the uncached store is made rather than trapped)
; A writeback store is always a two-uop flow (decode_uisa.sv: the store, then
; rd = rs1 + imm), so an uncached guest one traps (uop.vh in_flow) with
; nothing written: here a store to the test device's ID register, which would
; reset the device -- top.cc's device compare at the end finds the TICK reads
; before it intact -- and the base not written back.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, CM 10
        csrw dtt0, x1
        li x9, 0x50f00000
        ld.32.gd x10, 0(x9)           ; TICK = 1
        ld.32.gd x10, 0(x9)           ; TICK = 2
        ld.32.gd x10, 0(x9)           ; TICK = 3
        addi x2, x9, 8
        st.32.pre.gd x10, 4(x2)       ; ID (+12): the trap -- no reset, x2 kept
        halt 1
