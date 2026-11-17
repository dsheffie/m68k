; branch prediction: nested loops, an alternating branch, a period-3 pattern
; and branches packed into one fetch line, so the BTB names conditional and
; jal transfers in every slot and the PHT / tagged tables learn the patterns
_start:
        addi x20, x0, 0               ; checksum
        addi x1, x0, 0                ; i
        addi x2, x0, 40
Li:     addi x3, x0, 0                ; j
        addi x4, x0, 12
Lj:     addi x5, x0, 0                ; k
        addi x6, x0, 5
Lk:     add x20, x20, x5
        addi x5, x5, 1
        b.ne x5, x6, Lk               ; inner: taken 4 of 5
        ; alternating: taken on odd j
        andi x7, x3, 1
        b.eq x7, x0, Leven
        addi x20, x20, 3
        jal x0, Ljoin
Leven:  xori x20, x20, 0x5a
Ljoin:  ; period 3 on j (x8 counts 0,1,2,0,...)
        addi x8, x8, 1
        addi x9, x0, 3
        b.ne x8, x9, Lnr
        addi x8, x0, 0
        slli x10, x20, 1
        add x20, x20, x10
Lnr:    addi x3, x3, 1
        b.ne x3, x4, Lj
        ; four branches in one 16B line: two not taken, then a taken jal
        b.eq x1, x2, Lbad
        b.lt x2, x1, Lbad
        jal x0, Lpk
        addi x20, x20, 999            ; skipped
Lpk:    b.geu x1, x0, Lpk2            ; always taken (unsigned >= 0)
        addi x20, x20, 777            ; skipped
Lpk2:   addi x1, x1, 1
        b.ne x1, x2, Li
        add d0, x20, x0
        gexit
Lbad:   addi x20, x0, -1
        gexit
