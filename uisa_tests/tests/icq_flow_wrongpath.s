; args: --crack 2
; A flow that touches the test device only on the WRONG path: no trap, no
; device read.  The guest load at Lf is a flow (CRACK_LD: its load is uop 2)
; and its base is the device when x7 == 0, cached RAM otherwise; the branch
; before it skips it when x7 == 0.  When the branch mispredicts not-taken (x7 is
; random: about half the time), the load executes speculatively against the
; device and its uncached access in a flow completes as a fault (uop.vh
; in_flow) -- which never retires: the mispredict restarts first.  A divide
; ahead of each branch keeps it from retiring early, so the wrong path has
; time to run.  Architecturally the load reads only RAM; top.cc's device
; compare (RTL vs ISS) finds no read at all.
_start:
        li x1, 0x5000c040             ; DTT0: 0x50, CM 10
        csrw dtt0, x1
        li x1, 0x2545f491
        li x9, 0x50f00000             ; the device (TICK)
        li x19, 0x40000               ; RAM
        st.32.gd x19, 0(x19)
        addi x3, x0, 0
        addi x4, x0, 300
        addi x20, x0, 0
        addi x21, x0, 3
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x7, x1, 1
        sltiu x13, x7, 1              ; x13 = (x7 == 0)
        sub x13, x0, x13              ; all ones when x7 == 0
        xor x12, x9, x19
        and x12, x12, x13
        xor x12, x12, x19             ; x7 == 0 ? device : RAM
        divu x22, x1, x21             ; slow: holds the branch back from retiring
        add x7, x7, x22
        sub x7, x7, x22
        b.eq x7, x0, L2
Lf:     ld.32.gd x10, 0(x12)          ; RAM here; the device only when mispredicted
        add x20, x20, x10
L2:     addi x3, x3, 1
        b.ne x3, x4, L
        gexit
