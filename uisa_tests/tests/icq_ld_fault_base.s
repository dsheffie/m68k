; expect: misaligned access
; args: --crack 2
; icq_ld_fault.s with rd == rs1: the first uop overwrites the base itself with
; the (misaligned) address, the load through it faults; the base must keep its
; value.  The faulting load waits on a divide, so its first uop completes long
; after it was allocated, behind a stream of loads that commit.
_start:
        li x9, 0x40000
        li x1, 77
        addi x3, x0, 0
        addi x4, x0, 50
L:      ld.32.gd x5, 0(x9)
        add x5, x5, x3
        st.32.gd x5, 0(x9)
        addi x3, x3, 1
        b.ne x3, x4, L
        divu x2, x9, x1
        mul x2, x2, x1                ; 0x40000 / 77 * 77: not 4-aligned
        ld.16s.h x2, 1(x2)
        gexit
