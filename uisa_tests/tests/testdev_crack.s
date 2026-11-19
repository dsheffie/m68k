; args: --crack 15
; Hidden-space device accesses in flows: no trap, exact counts.  The test
; device (uisa_iss.hh testdev, 0x50f00000) through hidden space only (outside
; RAM: uncached) under every exact crack mode: each load is a two-uop flow
; (CRACK_LD puts a hidden load FIRST: rd = load; rd = rd + 0, so it is at the
; non-speculative point -- the ROB head -- when it goes), the stores flows
; (CRACK_ST: the store is uop 2, written after the flow commits; CRACK_WB3:
; the writeback store's store is uop 2 of 3).  Hidden-space accesses are
; millicode's own device accesses and never take the uncached-access-in-a-flow
; trap (uop.vh in_flow), which is for guest space (icq_flow_unc_*.s; under
; crack, testdev_count.s's guest reads would all trap).  TICK (+0) and FIFO
; (+8) are read under data-dependent branches (half of them mispredicted),
; whole words and halves; after each iteration COUNT (+4) must equal the reads
; the program made; top.cc compares the RTL's device with the ISS's at the end.
_start:
        li x9, 0x50f00000
        li x25, 0xf1f00000            ; FIFO's first value
        li x1, 0x2545f491
        addi x3, x0, 0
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
        andi x7, x1, 3
        b.eq x7, x0, A
        andi x8, x1, 4
        b.ne x8, x0, B
        ld.32.h x10, 8(x9)            ; FIFO
        add x11, x25, x22
        b.ne x10, x11, fail
        addi x22, x22, 1
        addi x20, x20, 1
        jal x0, C
A:      ld.32.h x10, 0(x9)            ; TICK
        addi x21, x21, 1
        addi x20, x20, 1
        b.ne x10, x21, fail
        andi x8, x1, 8
        b.eq x8, x0, C
        ld.32.h x10, 8(x9)            ; FIFO
        add x11, x25, x22
        b.ne x10, x11, fail
        addi x22, x22, 1
        addi x20, x20, 1
        jal x0, C
B:      ld.16u.h x10, 2(x9)           ; TICK's low half
        addi x21, x21, 1
        addi x20, x20, 1
        zext16 x12, x21
        b.ne x10, x12, fail
C:      ld.32.h x13, 4(x9)            ; COUNT
        b.ne x13, x20, fail
        ld.32.h x14, 12(x9)           ; ID: no side effect
        addi x3, x3, 1
        b.ne x3, x4, L
        st.32.h x0, 12(x9)            ; reset: a plain store, uop 2 of its flow
        ld.32.h x15, 4(x9)            ; 0
        b.ne x15, x0, fail
        ld.32.h x16, 0(x9)            ; 1
        ld.32.h x16, 0(x9)            ; 2
        addi x2, x9, 8
        st.32.pre.h x0, 4(x2)         ; reset: a writeback store (x2 = ID)
        ld.32.h x17, 0(x2)            ; ID
        ld.32.h x15, 4(x9)            ; 0
        b.ne x15, x0, fail
        ld.32.h x16, 0(x9)            ; 1
        gexit
fail:   halt 1
