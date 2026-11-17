; self-modifying code with NO cache maintenance: stores do not reach the L1I, the
; FTQ or the fetch queue, so until a cpush / cinv the core may run the old code (a
; stale copy) or the new (a line the L1I did not hold).  Either is architectural;
; the co-sim follows the RTL's fetch ("stale fetch (unflushed SMC)" in the log,
; top.cc) and the program records which version ran (x21: runs of the new code,
; x22: of the old) without judging it.  At the end a cpush makes the new code
; mandatory again.
; A slot is `addi x5, x0, N; jalr x0, x1, 0' (0x0450000N 0x38004000), in .data.
_start:
        li x12, 0x04500000
        addi x21, x0, 0
        addi x22, x0, 0
        ; ---- a hot slot (in the L1I) patched in place, run 32 times unflushed
        li x10, 0x8000
        jalr x1, x10, 0               ; old: x5 = 1
        ori x14, x12, 2
        st.32.h x14, 0(x10)           ; new: x5 = 2
        addi x18, x0, 32
        addi x13, x0, 2
Lrun:   jalr x1, x10, 0
        b.ne x5, x13, Lold
        addi x21, x21, 1
        jal x0, Lnext
Lold:   addi x22, x22, 1
Lnext:  addi x18, x18, -1
        b.ne x18, x0, Lrun
        ; ---- a slot never run before (not in the L1I): stored then run
        li x10, 0x8100
        ori x14, x12, 3
        st.32.h x14, 0(x10)
        jalr x1, x10, 0               ; old 1 or new 3
        addi x13, x0, 3
        b.ne x5, x13, Lold2
        addi x21, x21, 1
        jal x0, Lnext2
Lold2:  addi x22, x22, 1
Lnext2:
        ; ---- the code right after the store, in the same line: the fetch queue
        ; and FTQ already hold it (Lpatch is patched by the store before it)
        la x10, Lpatch
        li x14, 0x04500007            ; addi x5, x0, 7
        addi x5, x0, 0
        st.32.h x14, 0(x10)
Lpatch: addi x5, x0, 6                ; old 6, new 7
        addi x13, x0, 7
        b.ne x5, x13, Lold3
        addi x21, x21, 1
        jal x0, Lnext3
Lold3:  addi x22, x22, 1
Lnext3:
        ; ---- a cpush ends it: the new code from now on
        li x10, 0x8000
        cpush x10, 3
        jalr x1, x10, 0
        addi x13, x0, 2
        b.ne x5, x13, fail
        gexit
fail:   halt 1

.data 0x8000
.word 0x04500001 0x38004000
.data 0x8100
.word 0x04500001 0x38004000
