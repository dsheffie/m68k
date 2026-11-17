; cinv: invalidate WITHOUT write back (68040 CINVL / CINVP / CINVA).
;  D-cache: a dirty line is DISCARDED -- a later load sees memory's old value (the
;  co-sim's memory loses the same data, l1d_discard in top.cc), whether that value is
;  in DRAM or still in a dirty L2 line, and a dirty line outside the scope survives.
;  I-cache only, after a store still dirty in the L1D, no push: a 68040 in copyback
;  mode would fetch memory's old code; this core's L1I fill takes the dirty L1D copy
;  through the inclusive L2 (l2.sv w_ifill_pd), so the NEW code runs (as on a 68040
;  in write-through mode).  Checked strictly: no stale fetch after the cinv.
;  Both on code: the new code is discarded with the D line, so the OLD code runs.
_start:
        li x20, 0x11111111            ; memory's value
        li x21, 0x22222222            ; the value cinv must lose
        li x22, 0x33333333
        ; ---- D1: line pushed (memory = A), then dirtied (B), cinv D line -> A
        li x10, 0x20000
        st.32.h x20, 4(x10)
        cpush x10, 1
        st.32.h x21, 4(x10)
        ld.32.h x5, 4(x10)            ; B (from the L1D)
        b.ne x5, x21, fail
        addi x11, x10, 12             ; any address in the line
        cinv x11, 1
        ld.32.h x5, 4(x10)
        b.ne x5, x20, fail
        ; ---- D2: never pushed: memory still holds the image's value (0x5a5a5a5a)
        li x10, 0x20010
        li x23, 0x5a5a5a5a
        st.32.h x21, 0(x10)
        st.32.h x22, 8(x10)
        cinv x10, 1
        ld.32.h x5, 0(x10)
        b.ne x5, x23, fail
        ld.32.h x5, 8(x10)
        b.ne x5, x0, fail
        ; ---- D3: memory's value in a DIRTY L2 line: store A, evict it from the L1D
        ; (64 KB direct mapped: the store at +64 KB takes the set), load it back clean,
        ; dirty it with B, cinv D line -> A (the L2's dirty copy goes to DRAM, not away)
        li x10, 0x24000
        li x16, 0x34000
        st.32.h x20, 0(x10)
        st.32.h x22, 0(x16)           ; evicts 0x24000 to the L2 (dirty there)
        st.32.h x22, 0(x10)           ; evicts 0x34000; 0x24000 back in, dirty with B'
        cpush x10, 1                  ; now memory = 0x33333333 at 0x24000
        ld.32.h x5, 0(x10)
        st.32.h x20, 0(x16)           ; 0x34000 = A, dirty in the L1D
        st.32.h x21, 0(x10)           ; evicts 0x34000 (dirty L2), 0x24000 = B dirty
        st.32.h x21, 0(x16)           ; evicts 0x24000 (B to the L2), 0x34000 dirty
        ld.32.h x5, 0(x10)            ; 0x24000 back in the L1D, clean (B, from the L2)
        st.32.h x20, 0(x10)           ; dirty with A
        cinv x10, 1                   ; drops A; the L2's B (memory's) survives
        ld.32.h x5, 0(x10)
        b.ne x5, x21, fail
        ld.32.h x5, 0(x16)            ; untouched: B
        b.ne x5, x21, fail
        ; ---- D4: page: 32 lines of 0x21000 pushed (i), dirtied (-i), cinv D page;
        ; a dirty line in the next page (0x22000) survives
        li x10, 0x21000
        addi x18, x0, 0
        addi x19, x0, 32
Lp1:    slli x15, x18, 7              ; every 128 bytes
        add x15, x15, x10
        st.32.h x18, 0(x15)
        addi x18, x18, 1
        b.ne x18, x19, Lp1
        cpush x10, 5
        addi x18, x0, 0
Lp2:    slli x15, x18, 7
        add x15, x15, x10
        sub x14, x0, x18
        st.32.h x14, 0(x15)
        addi x18, x18, 1
        b.ne x18, x19, Lp2
        li x16, 0x22000
        st.32.h x22, 0(x16)
        addi x11, x10, 0x7ff
        cinv x11, 5
        addi x18, x0, 0
Lp3:    slli x15, x18, 7
        add x15, x15, x10
        ld.32.h x14, 0(x15)
        b.ne x14, x18, fail
        addi x18, x18, 1
        b.ne x18, x19, Lp3
        ld.32.h x5, 0(x16)
        b.ne x5, x22, fail
        ; ---- D5: all: lines in three pages pushed, dirtied, cinv D all
        li x10, 0x28000
        li x16, 0x29010
        li x17, 0x2a020
        st.32.h x20, 0(x10)
        st.32.h x20, 0(x16)
        st.32.h x20, 0(x17)
        cpush x0, 9
        st.32.h x21, 0(x10)
        st.32.h x21, 0(x16)
        st.32.h x22, 0(x17)
        cinv x0, 9
        ld.32.h x5, 0(x10)
        b.ne x5, x20, fail
        ld.32.h x5, 0(x16)
        b.ne x5, x20, fail
        ld.32.h x5, 0(x17)
        b.ne x5, x20, fail
        ; ---- I1: cinv I alone after a store still dirty in the L1D: new code here
        li x12, 0x04500000
        li x10, 0x8000
        jalr x1, x10, 0               ; old: x5 = 1 (in the L1I)
        ori x14, x12, 2
        st.32.h x14, 0(x10)           ; dirty in the L1D, not pushed
        cinv x10, 2
        jalr x1, x10, 0
        addi x13, x0, 2
        b.ne x5, x13, fail
        ; ---- I2: same, page scope
        li x10, 0x8400
        jalr x1, x10, 0
        ori x14, x12, 3
        st.32.h x14, 0(x10)
        cinv x10, 6
        jalr x1, x10, 0
        addi x13, x0, 3
        b.ne x5, x13, fail
        ; ---- B1: cinv D|I of a patched line: the store is lost, the OLD code runs
        li x10, 0x8010
        jalr x1, x10, 0               ; old: x5 = 1
        ori x14, x12, 4
        st.32.h x14, 0(x10)
        cinv x10, 3
        jalr x1, x10, 0
        addi x13, x0, 1
        b.ne x5, x13, fail
        ld.32.h x5, 0(x10)            ; and memory holds the old word
        li x13, 0x04500001
        b.ne x5, x13, fail
        ; ---- B2: the same with cinv D|I all
        li x10, 0x8020
        jalr x1, x10, 0
        ori x14, x12, 5
        st.32.h x14, 0(x10)
        cinv x0, 11
        jalr x1, x10, 0
        addi x13, x0, 1
        b.ne x5, x13, fail
        gexit
fail:   halt 1

.data 0x20010
.word 0x5a5a5a5a
.data 0x8000
.word 0x04500001 0x38004000
.data 0x8010
.word 0x04500001 0x38004000
.data 0x8020
.word 0x04500001 0x38004000
.data 0x8400
.word 0x04500001 0x38004000
