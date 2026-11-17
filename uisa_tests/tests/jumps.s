; jal (link and no link), jalr (computed, offset, low bits ignored), bx tables
_start:
        jal x1, Lfwd                 ; forward, links
        addi x2, x0, 99              ; skipped
Lfwd:   addi x3, x0, 1
        la x5, Ltgt
        jalr x6, x5, 0               ; computed jump, links
        addi x2, x0, 98              ; skipped
Ltgt:   la x5, Ltgt2
        addi x5, x5, -5              ; jalr adds 6 then clears the low two bits
        jalr x0, x5, 6
        addi x2, x0, 97              ; skipped
Ltgt2:  jal x0, Lback2
Lback1: addi x7, x7, 1               ; reached backwards
        jal x0, Ldone_back
Lback2: jal x8, Lback1
Ldone_back:
        ; bx: next pc = pc + 4 + (field << 2): a table of jal slots
        addi x10, x0, 0              ; i
        addi x11, x0, 0              ; sum
Lbxloop:
        slli x12, x10, 4             ; the field at bits 6:4
        xori x12, x12, 0x30f         ; garbage outside the field
        bx x12, 4, 3
        jal x0, Lc0
        jal x0, Lc1
        jal x0, Lc2
        jal x0, Lc3
        jal x0, Lc4
        jal x0, Lc5
        jal x0, Lc6
        jal x0, Lc7
Lc0:    addi x11, x11, 1
        jal x0, Lnext
Lc1:    addi x11, x11, 10
        jal x0, Lnext
Lc2:    addi x11, x11, 100
        jal x0, Lnext
Lc3:    addi x11, x11, 1000
        jal x0, Lnext
Lc4:    slli x11, x11, 1
        jal x0, Lnext
Lc5:    addi x11, x11, -3
        jal x0, Lnext
Lc6:    xori x11, x11, 0x55
        jal x0, Lnext
Lc7:    addi x11, x11, 7
Lnext:  addi x10, x10, 1
        addi x13, x0, 8
        b.ne x10, x13, Lbxloop
        ; bx with a zero-width field (wid 0 = 32 bits) and offset 0: slot = rs1
        addi x14, x0, 2
        bx x14, 0, 0
        addi x15, x0, 1              ; slot 0
        addi x15, x0, 2              ; slot 1
        addi x15, x15, 3             ; slot 2: taken here
        ; bx with field 0: falls into the next instruction
        bx x0, 0, 4
        addi x16, x0, 5
        gexit
