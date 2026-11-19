; args: --crack 2 --mmu-ctrl 0x8800
; uncached loads in flows (CRACK_LD, decode_uisa.sv) at the non-speculative
; point, which is the plain ROB head (core.sv head_of_rob_ptr).  With the
; hidden data cache off (MCR.DE clear) every hidden-space load is uncached and
; must reach memory only when non-speculative; a cracked hidden load is its
; flow's FIRST uop (rd = load; rd = rd + 0), so it is at the head when all
; older instructions have retired.  The guest loads stay cached (CACR.DE on)
; and are their flows' SECOND uop (rd = rs1 + imm; rd = load (rd)),
; speculative as ever.  (An uncached guest load in a flow traps instead:
; icq_flow_unc_ld.s.)  A loop of loads and stores under data-dependent
; branches, the loads feeding the branches, checked by a checksum; top.cc
; stops a run that stops retiring.
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 200
        addi x20, x0, 0
L:      slli x6, x1, 13
        xor x1, x1, x6
        srli x6, x1, 17
        xor x1, x1, x6
        slli x6, x1, 5
        xor x1, x1, x6
        andi x2, x1, 0xfc
        add x2, x2, x9
        st.32.h x1, 0(x2)
        ld.32.h x8, 0(x2)
        b.ne x8, x1, fail
        ld.8u.gd x10, 3(x2)
        andi x7, x10, 1
        b.eq x7, x0, L2
        ld.16s.gp x11, 2(x2)
        add x20, x20, x11
        ld.32.h x2, 0(x2)             ; rd == rs1
        xor x20, x20, x2
L2:     add x20, x20, x10
        addi x3, x3, 1
        b.ne x3, x4, L
        gexit
fail:   halt 1
