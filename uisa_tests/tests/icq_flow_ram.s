; args: --crack 47
; Guest-space flows on cached RAM never trap: under crack 47 (decode_uisa.sv:
; writeback stores in three uops, loads, stores and ALU ops in two, cas as the
; PLA's serialized flow, CRACK_CASEA) every guest load, store, writeback store
; and cas is a multi-uop instruction, through a DTT that maps RAM copyback
; (CM 01), the translation-off default (CM 00, write-through: cached) and .ga,
; under data-dependent branches (about half mispredict).  Only an UNCACHED
; guest access in a flow traps (icq_flow_unc_*.s); these all commit, checked
; by the co-sim compare and a checksum.
_start:
        li x1, 0x0000c020             ; DTT0: 0x00, S either, CM 01
        csrw dtt0, x1
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        li x4, 600
        addi x20, x0, 0
        st.32.gd x0, 0x400(x9)        ; the cas counter
L:      slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x2, x1, 0x3f0
        add x2, x2, x9
        st.32.pre.gd x1, 4(x2)        ; x2 = base + 4
        ld.32.gp x8, 0(x2)            ; no TTR for gp: CM 00
        add x20, x20, x8
        andi x7, x1, 1
        b.eq x7, x0, La
        st.16.post.gd x20, 2(x2)      ; x2 = base + 6
        ld.16u.ga x10, -2(x2)
        xor x20, x20, x10
La:     andi x7, x1, 2
        b.eq x7, x0, Lb
        addi x12, x9, 0x400
        ld.32.gd x13, 0(x12)          ; the counter
        addi x14, x13, 1
        andi x15, x1, 4
        add x13, x13, x15             ; sometimes stale: the cas fails
        cas.32.gd x14, x13, 0(x12)    ; cas at uop 3 (imm[2] clear)
        add x20, x20, x14
        ld.32.gd x13, 0(x12)
        addi x14, x13, 3
        addi x12, x12, -4
        cas.32.gp x14, x13, 4(x12)    ; cas at uop 2 (imm[2] set)
        xor x20, x20, x14
Lb:     st.8.gd x1, 1(x2)
        ld.8s.gd x11, 1(x2)
        add x20, x20, x11
        addi x3, x3, 1
        b.ne x3, x4, L
        ld.32.gd x21, 0x400(x9)
        gexit
