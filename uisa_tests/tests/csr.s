; csrw / csrs / csrc / csrr, write masks, back to back with dependent ALU ops
_start:
        li x1, 0xffffffff
        csrw vbr, x1
        csrr x2, vbr
        csrw sfc, x1                  ; 3-bit
        csrr x3, sfc
        li x4, 0x12345678
        csrw cacr, x4                 ; mask 0x80008000
        csrr x5, cacr
        csrs cacr, x1
        csrr x6, cacr
        li x7, 0x8000
        csrc cacr, x7
        csrr x8, cacr
        csrw scratch_base, x4
        addi x9, x0, 0
        addi x10, x0, 10
Lloop:  csrr x11, scratch_base
        addi x11, x11, 3
        csrw scratch_base, x11
        csrs mstatus, x11
        csrc mstatus, x9
        addi x9, x9, 1
        b.ne x9, x10, Lloop
        csrr d0, scratch_base
        csrr d1, mstatus
        csrw 0x99, x4                 ; an unnamed CSR: all bits writable
        csrr d2, 0x99
        csrr x0, vbr                  ; rd = x0: no effect
        fence
        csrr d3, sfc
        gexit
