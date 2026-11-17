; the ICQ (core.sv) with a BTB false hit on a cracked instruction: a writeback
; store (two uops, decode_uisa.sv) fetched where the BTB still holds a taken jal.
; Decode makes the instruction's LAST uop serializing (it restarts at pc + 4),
; and that uop waits for the ROB to hold nothing but its own instruction's
; earlier uop, which cannot retire before it (ALLOC_FOR_SERIALIZE with an open
; flow; WAIT_FOR_SERIALIZE_AND_RESTART commits the store first).  A slot in
; .data: `jal x0, 8; addi x6, x6, 1; jalr x0, x1, 0' runs until the BTB has
; the jal, then the jal becomes `st.32.pre.h x5, 4(x2)' (cpush D|I: the new
; code is fetched), and runs again: the store and the base update both happen
; and x6 counts the fall-through.  Eight slots, twice each.
_start:
        li x2, 0x40000
        li x5, 0x5a5a0000
        li x12, 0xf0208504            ; st.32.pre.h x5, 4(x2)
        li x13, 0x34000002            ; jal x0, 8
        addi x6, x0, 0
        addi x20, x0, 0               ; pass
Lpass:  li x10, 0x8000
        addi x21, x0, 0               ; slot
Lslot:  addi x22, x0, 0
Ltrain: jalr x1, x10, 0               ; the jal: taken, x6 unchanged
        addi x22, x22, 1
        addi x23, x0, 24
        b.ne x22, x23, Ltrain
        st.32.h x12, 0(x10)           ; jal -> st.32.pre.h
        cpush x10, 3
        addi x5, x5, 1
        jalr x1, x10, 0               ; the store, then addi x6
        st.32.h x13, 0(x10)           ; back to the jal for the next pass
        cpush x10, 3
        addi x10, x10, 64
        addi x21, x21, 1
        addi x23, x0, 8
        b.ne x21, x23, Lslot
        addi x20, x20, 1
        addi x23, x0, 2
        b.ne x20, x23, Lpass
        addi x23, x0, 16              ; every fall-through ran once
        b.ne x6, x23, fail
        li x9, 0x40040                ; 16 pre-increments of 4
        b.ne x2, x9, fail
        gexit
fail:   halt 1
.data 0x8000
.word 0x34000002 0x04618001 0x38004000
.data 0x8040
.word 0x34000002 0x04618001 0x38004000
.data 0x8080
.word 0x34000002 0x04618001 0x38004000
.data 0x80c0
.word 0x34000002 0x04618001 0x38004000
.data 0x8100
.word 0x34000002 0x04618001 0x38004000
.data 0x8140
.word 0x34000002 0x04618001 0x38004000
.data 0x8180
.word 0x34000002 0x04618001 0x38004000
.data 0x81c0
.word 0x34000002 0x04618001 0x38004000
