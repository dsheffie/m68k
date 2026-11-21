; tlbflush (W2): every imm form (page / all, non-global, user), serializing,
; between guest accesses and writes of the MMU CSRs (TC with E clear, the
; TTRs, URP, SRP; each a flush too), with TC.E = 0.  No ATC is built yet:
; nothing observable changes but the CSRs (exec.sv atc_flush has no consumer)
_start:
        li x1, 0x40000
        li x2, 0x0badf00d
        st.32.gd x2, 0(x1)
        tlbflush x1, 1                ; PFLUSH (An)
        ld.32.gd x3, 0(x1)
        tlbflush x1, 3                ; PFLUSHN (An)
        addi x3, x3, 1
        st.32.gd x3, 4(x1)
        tlbflush x0, 0                ; PFLUSHA
        tlbflush x0, 2                ; PFLUSHAN
        tlbflush x1, 5                ; page, user only
        tlbflush x1, 7
        ld.32.gd x4, 4(x1)
        li x5, 0xffffffff
        csrw tc, x5                   ; mask 0xc000: E set
        csrr x6, tc
        csrw tc, x0                   ; E clear before any access
        li x7, 0x4000
        csrw tc, x7                   ; P only
        csrw urp, x5
        csrw srp, x5
        csrr x8, urp
        csrr x9, srp
        li x10, 0x7f00c204            ; DTT1: region 0x7f, W (never accessed)
        csrw dtt1, x10
        csrw itt1, x10
        csrr x11, dtt1
        tlbflush x1, 1
        ld.32.gd x12, 0(x1)
        addi x13, x0, 0
        addi x14, x0, 8
Lloop:  tlbflush x1, 3
        ld.32.gd x15, 0(x1)
        add x13, x13, x15
        st.32.gd x13, 8(x1)
        csrw dtt0, x0
        addi x14, x14, -1
        b.ne x14, x0, Lloop
        csrw dtt1, x0
        csrw itt1, x0
        csrw tc, x0
        tlbflush x0, 0
        ld.32.gd d0, 8(x1)
        gexit
