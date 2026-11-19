; args: --crack 32
; Serialized cas flows (CRACK_CASEA, decode_uisa.sv: the PLA's cas shape,
; tmp = rs1 + imm; [tmp = tmp + 0;] cas (tmp)): the cas is uop 2 (imm[2] set)
; or uop 3 (imm[2] clear), never its flow's first.  A cas must run at the
; non-speculative point, which is the plain ROB head, so the flow is
; serialized whole: decode marks its first uop, core.sv's ALLOC_FOR_SERIALIZE
; waits for an empty ROB and allocates the entire flow and nothing else, and
; in WAIT_FOR_SERIALIZE_AND_RESTART every uop of that one instruction is
; non-speculative (core.sv rob_one_insn): the cas goes, the flow commits
; whole, the front end refetches at pc + 4.  Cases: every address space,
; success and failure, rd as the compare value, rd = x0, and a counter loop
; under data-dependent branches (about half mispredict) and calls, with plain
; loads and stores around it.
_start:
        li x2, 0x40000
        li x3, 0x11111111
        st.32.h x3, 0(x2)
        st.32.h x3, 4(x2)
        li x4, 0x22222222
        add x5, x3, x0
        add x6, x4, x0
        cas.32.h x6, x5, 0(x2)        ; uop 3: succeeds
        ld.32.h x7, 0(x2)
        add x8, x4, x0
        cas.32.gd x8, x5, 4(x2)       ; uop 2: [buf+4] is x3: succeeds
        ld.32.h x9, 4(x2)
        add x10, x3, x0
        cas.32.gp x10, x10, 0(x2)     ; uop 3, rd the compare value: fails
        addi x11, x0, -1
        cas.32.ga x11, x3, -4(x2)     ; uop 2, [buf - 4] is 0: fails
        cas.32.h x0, x7, 0(x2)        ; uop 3, rd = x0: stores 0
        ld.32.h x12, 0(x2)
        li x1, 0x2545f491
        addi x13, x0, 300
        addi x20, x2, 16
        st.32.h x0, 0(x20)
        st.32.h x0, 4(x20)
Lc:     slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x16, x1, 1
        b.eq x16, x0, Ld
        ld.32.gd x14, 0(x20)
        addi x15, x14, 1
        andi x17, x1, 2
        add x14, x14, x17             ; sometimes stale
        cas.32.gd x15, x14, 0(x20)    ; uop 3
        add x18, x18, x15
        jal x0, Le
Ld:     ld.32.h x14, 4(x20)
        addi x15, x14, 5
        andi x17, x1, 4
        add x14, x14, x17
        addi x21, x20, 8
        cas.32.h x15, x14, -4(x21)    ; uop 2
        xor x18, x18, x15
        call sub1
Le:     st.32.h x1, 12(x2)
        ld.32.h x17, 12(x2)
        xor x18, x18, x17
        addi x13, x13, -1
        b.ne x13, x0, Lc
        ld.32.h x19, 0(x20)
        ld.32.h x22, 4(x20)
        gexit
sub1:   addi x23, x23, 1
        ret
