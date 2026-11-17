; expect: misaligned access
; args: --crack 2
; the ICQ (core.sv): a fault after a VISIBLE write of the same instruction.
; With CRACK_LD (decode_uisa.sv) a load is rd = rs1 + imm; rd = load (rd): the
; first uop writes rd itself.  A misaligned load faults on the second uop; rd
; must keep its old value (top.cc checks the registers at the stop, and that
; no part of the instruction committed).  Before it, a loop of cracked loads
; (rd == rs1 too, every size and space) under data-dependent branches.
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 300
        addi x20, x0, 0
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0x3fc
        add x2, x2, x9
        st.32.h x1, 0(x2)
        ld.32.h x8, 0(x2)
        ld.16s.gd x10, 2(x2)
        ld.8u.gp x11, 3(x2)
        add x20, x20, x8
        xor x20, x20, x10
        andi x7, x1, 1
        b.eq x7, x0, L2
        ld.32.h x2, 0(x2)             ; rd == rs1
        xor x20, x20, x2
L2:     sub x20, x20, x11
        addi x3, x3, 1
        b.ne x3, x4, L
        li x8, 0x12345678             ; must survive
        andi x2, x1, 0x3fc
        add x2, x2, x9
        ld.32.h x8, 2(x2)             ; x8 = x2 + 2 (uop 1), then the fault
        addi x8, x8, 1                ; not reached
        gexit
