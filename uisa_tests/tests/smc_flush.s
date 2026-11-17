; self-modifying code with the 68040's cache contract (decode_uisa.sv cpush/cinv):
; each slot runs once (so its line is in the L1I), is overwritten with new code,
; flushed, and run again.  After the flush the NEW code must run: the program
; checks it (halt on failure) and the co-sim allows no stale fetch once a cpush /
; cinv of the I-cache has covered the line (top.cc).  Scopes: line (cpush D then
; cpush I, cpush D|I in one, the cpush D + cinv I idiom, both sides of a line
; boundary), page (several lines of a page), all (slots in three pages); then the
; same slot patched and flushed 64 times; then the I-cache alone, line, page, all.
; A slot is `addi x5, x0, N; jalr x0, x1, 0' (0x0450000N 0x38004000), in .data.
_start:
        li x12, 0x04500000            ; addi x5, x0, 0: OR in the new value
        ; ---- T1: line, cpush D then cpush I, address mid-line
        li x10, 0x8000
        jalr x1, x10, 0
        addi x13, x0, 1
        b.ne x5, x13, fail
        ori x14, x12, 2
        st.32.h x14, 0(x10)
        addi x11, x10, 8
        cpush x11, 1
        cpush x11, 2
        jalr x1, x10, 0
        addi x13, x0, 2
        b.ne x5, x13, fail
        ; ---- T2: line, cpush D|I, address = last byte of the line
        li x10, 0x8010
        jalr x1, x10, 0
        addi x13, x0, 1
        b.ne x5, x13, fail
        ori x14, x12, 3
        st.32.h x14, 0(x10)
        addi x11, x10, 15
        cpush x11, 3
        jalr x1, x10, 0
        addi x13, x0, 3
        b.ne x5, x13, fail
        ; ---- T3: line, cpush D + cinv I (the 68040 idiom)
        li x10, 0x8020
        jalr x1, x10, 0
        addi x13, x0, 1
        b.ne x5, x13, fail
        ori x14, x12, 4
        st.32.h x14, 0(x10)
        cpush x10, 1
        cinv x10, 2
        jalr x1, x10, 0
        addi x13, x0, 4
        b.ne x5, x13, fail
        ; ---- T4: a slot across a line boundary (0x803c | 0x8040): both lines patched,
        ; flushed by their own cpush at 0x803f (last byte) and 0x8040 (first byte)
        li x10, 0x803c
        jalr x1, x10, 0               ; x5 = 1, x6 = 1
        addi x13, x0, 1
        b.ne x5, x13, fail
        b.ne x6, x13, fail
        ori x14, x12, 5
        st.32.h x14, 0(x10)           ; addi x5, x0, 5
        li x15, 0x04600006
        st.32.h x15, 4(x10)           ; addi x6, x0, 6
        addi x11, x10, 3
        cpush x11, 3                  ; 0x803f: the first line only
        jalr x1, x10, 0               ; line 0x8040 may still be stale: x6 either
        addi x13, x0, 5
        b.ne x5, x13, fail
        addi x11, x10, 4
        cpush x11, 3                  ; 0x8040
        jalr x1, x10, 0
        addi x13, x0, 5
        b.ne x5, x13, fail
        addi x13, x0, 6
        b.ne x6, x13, fail
        ; ---- T5: page, cpush D|I page, three lines of the page 0x9000
        li x10, 0x9000
        li x16, 0x9400
        li x17, 0x9ff0
        jalr x1, x10, 0
        jalr x1, x16, 0
        jalr x1, x17, 0
        ori x14, x12, 7
        st.32.h x14, 0(x10)
        ori x14, x12, 8
        st.32.h x14, 0(x16)
        ori x14, x12, 9
        st.32.h x14, 0(x17)
        li x11, 0x9abc                ; any address in the page
        cpush x11, 7
        jalr x1, x10, 0
        addi x13, x0, 7
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 8
        b.ne x5, x13, fail
        jalr x1, x17, 0
        addi x13, x0, 9
        b.ne x5, x13, fail
        ; ---- T6: page, cpush D page then cinv I page (0xa000)
        li x10, 0xa000
        li x16, 0xa800
        jalr x1, x10, 0
        jalr x1, x16, 0
        ori x14, x12, 10
        st.32.h x14, 0(x10)
        ori x14, x12, 11
        st.32.h x14, 0(x16)
        cpush x16, 5
        cinv x10, 6
        jalr x1, x10, 0
        addi x13, x0, 10
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 11
        b.ne x5, x13, fail
        ; ---- T7: all, cpush D|I all, slots in three pages
        li x10, 0x8050
        li x16, 0xb000
        li x17, 0xc000
        jalr x1, x10, 0
        jalr x1, x16, 0
        jalr x1, x17, 0
        ori x14, x12, 12
        st.32.h x14, 0(x10)
        ori x14, x12, 13
        st.32.h x14, 0(x16)
        ori x14, x12, 14
        st.32.h x14, 0(x17)
        cpush x0, 11
        jalr x1, x10, 0
        addi x13, x0, 12
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 13
        b.ne x5, x13, fail
        jalr x1, x17, 0
        addi x13, x0, 14
        b.ne x5, x13, fail
        ; ---- T8: all, cpush D all then cpush I all
        li x10, 0x8060
        li x16, 0xb100
        jalr x1, x10, 0
        jalr x1, x16, 0
        ori x14, x12, 15
        st.32.h x14, 0(x10)
        ori x14, x12, 16
        st.32.h x14, 0(x16)
        cpush x0, 9
        cpush x0, 10
        jalr x1, x10, 0
        addi x13, x0, 15
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 16
        b.ne x5, x13, fail
        ; ---- T9: one slot patched and flushed 64 times (line, D|I)
        li x10, 0x8070
        addi x18, x0, 100
        addi x19, x0, 164
Lrep:   jalr x1, x10, 0
        or x14, x12, x18
        st.32.h x14, 0(x10)
        addi x11, x10, 4
        cpush x11, 3
        jalr x1, x10, 0
        b.ne x5, x18, fail
        addi x18, x18, 1
        b.ne x18, x19, Lrep
        ; ---- T10-T12: the I-cache alone (cpush I: = cinv I), the store still dirty
        ; in the L1D.  Here only the L1I invalidate can end the stale copy: a push of
        ; the D line (T1-T9) also drops the line from the L1I, because the L1I is
        ; inclusive in the L2 and the push goes through the L2 (l2.sv).  The refetch
        ; takes the dirty L1D line (smc_cinv.s).
        li x10, 0x8080                ; line
        jalr x1, x10, 0
        ori x14, x12, 17
        st.32.h x14, 0(x10)
        cpush x10, 2
        jalr x1, x10, 0
        addi x13, x0, 17
        b.ne x5, x13, fail
        li x10, 0xd000                ; page
        li x16, 0xd7f0
        jalr x1, x10, 0
        jalr x1, x16, 0
        ori x14, x12, 18
        st.32.h x14, 0(x10)
        ori x14, x12, 19
        st.32.h x14, 0(x16)
        cpush x16, 6
        jalr x1, x10, 0
        addi x13, x0, 18
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 19
        b.ne x5, x13, fail
        li x10, 0x8090                ; all
        li x16, 0xe000
        jalr x1, x10, 0
        jalr x1, x16, 0
        ori x14, x12, 20
        st.32.h x14, 0(x10)
        ori x14, x12, 21
        st.32.h x14, 0(x16)
        cpush x0, 10
        jalr x1, x10, 0
        addi x13, x0, 20
        b.ne x5, x13, fail
        jalr x1, x16, 0
        addi x13, x0, 21
        b.ne x5, x13, fail
        gexit
fail:   halt 1

.data 0x8000
.word 0x04500001 0x38004000
.data 0x8010
.word 0x04500001 0x38004000
.data 0x8020
.word 0x04500001 0x38004000
.data 0x803c
.word 0x04500001 0x04600001 0x38004000
.data 0x8050
.word 0x04500001 0x38004000
.data 0x8060
.word 0x04500001 0x38004000
.data 0x8070
.word 0x04500001 0x38004000
.data 0x9000
.word 0x04500001 0x38004000
.data 0x9400
.word 0x04500001 0x38004000
.data 0x9ff0
.word 0x04500001 0x38004000
.data 0xa000
.word 0x04500001 0x38004000
.data 0xa800
.word 0x04500001 0x38004000
.data 0xb000
.word 0x04500001 0x38004000
.data 0xb100
.word 0x04500001 0x38004000
.data 0xc000
.word 0x04500001 0x38004000
.data 0x8080
.word 0x04500001 0x38004000
.data 0x8090
.word 0x04500001 0x38004000
.data 0xd000
.word 0x04500001 0x38004000
.data 0xd7f0
.word 0x04500001 0x38004000
.data 0xe000
.word 0x04500001 0x38004000
