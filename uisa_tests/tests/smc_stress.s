; a stress mix of code generation, stores, cache maintenance and execution: 600
; rounds of a xorshift32 choice.  Each round writes `addi x5, x0, k' over the first
; word of one of 32 slots (8 per page in 4 pages, the odd ones straddling a line
; boundary; the slot's second word is `jalr x0, x1, 0'), stores to a data buffer,
; then one of:
;   0 nothing (the old or the new code may run)
;   1 cpush D|I line            2 cpush D|I page          3 cpush D line + cinv I line
;   4 cinv I line (the store still dirty in the L1D: this core fetches it, see
;     smc_cinv.s)                6 cpush I line (= cinv I)
;   5 cinv D line, or rarely cinv D all: the new code is DISCARDED (memory's runs)
;   7 rarely cpush D|I all, else nothing
; and calls the slot.  After 1, 2, 3, 4, 6 and 7-all the new k must run (checked
; here, and by the co-sim's no-stale-after-flush rule); x7 sums every run.
_start:
        li x12, 0x04500000            ; addi x5, x0, 0
        li x15, 0x38004000            ; jalr x0, x1, 0
        li x16, 0x40000               ; slots
        li x17, 0x30000               ; data buffer
        ; the slots: addi x5, x0, 0; jalr x0, x1, 0
        addi x21, x0, 0
        addi x19, x0, 32
Linit:  jal x26, Lslot
        st.32.h x12, 0(x10)
        st.32.h x15, 4(x10)
        addi x21, x21, 1
        b.ne x21, x19, Linit
        cpush x0, 11
        li x20, 0x12345678            ; xorshift32 state
        addi x7, x0, 0
        addi x18, x0, 0
        addi x19, x0, 600
Lm:     slli x13, x20, 13
        xor x20, x20, x13
        srli x13, x20, 17
        xor x20, x20, x13
        slli x13, x20, 5
        xor x20, x20, x13
        andi x21, x20, 31             ; slot
        jal x26, Lslot
        srli x22, x20, 5
        andi x22, x22, 2047           ; k
        or x14, x12, x22
        st.32.h x14, 0(x10)
        srli x13, x20, 16             ; a data store
        andi x13, x13, 255
        slli x13, x13, 2
        add x13, x13, x17
        st.32.h x20, 0(x13)
        srli x23, x20, 24
        andi x23, x23, 7              ; op
        srli x24, x20, 27
        andi x24, x24, 15             ; 0: the rare variant
        addi x25, x0, 1               ; the new code must run
        addi x13, x0, 1
        b.eq x23, x13, Op1
        addi x13, x0, 2
        b.eq x23, x13, Op2
        addi x13, x0, 3
        b.eq x23, x13, Op3
        addi x13, x0, 4
        b.eq x23, x13, Op4
        addi x13, x0, 5
        b.eq x23, x13, Op5
        addi x13, x0, 6
        b.eq x23, x13, Op6
        addi x13, x0, 7
        b.eq x23, x13, Op7
        addi x25, x0, 0
        jal x0, Lrun
Op1:    cpush x10, 3
        jal x0, Lrun
Op2:    cpush x10, 7
        jal x0, Lrun
Op3:    cpush x10, 1
        cinv x10, 2
        jal x0, Lrun
Op4:    cinv x10, 2
        jal x0, Lrun
Op5:    addi x25, x0, 0
        b.ne x24, x0, Op5l
        cinv x0, 9
        jal x0, Lrun
Op5l:   cinv x10, 1
        jal x0, Lrun
Op6:    cpush x10, 2
        jal x0, Lrun
Op7:    b.eq x24, x0, Op7a
        addi x25, x0, 0
        jal x0, Lrun
Op7a:   cpush x0, 11
Lrun:   jalr x1, x10, 0
        add x7, x7, x5
        b.eq x25, x0, Lnext
        b.ne x5, x22, fail
Lnext:  addi x18, x18, 1
        b.ne x18, x19, Lm
        ; read the data buffer back
        addi x21, x0, 0
        addi x8, x0, 0
        addi x19, x0, 256
Lsum:   slli x13, x21, 2
        add x13, x13, x17
        ld.32.h x14, 0(x13)
        add x8, x8, x14
        addi x21, x21, 1
        b.ne x21, x19, Lsum
        gexit
fail:   halt 1

; x10 = slot x21: page x21 >> 3, 0x200 apart, the odd ones 12 bytes in (across a line)
Lslot:  srli x10, x21, 3
        slli x10, x10, 12
        add x10, x10, x16
        andi x11, x21, 7
        slli x11, x11, 9
        add x10, x10, x11
        andi x11, x21, 1
        sub x11, x0, x11
        andi x11, x11, 12
        add x10, x10, x11
        jalr x0, x26, 0
