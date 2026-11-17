; flag rename stress: NZVC and X are renamed apart, so
;  - an X reader after a run of NZVC-only writers reads the older X writer's X
;  - an NZVC reader after X-reading shifts reads the shift's NZVC, not that of
;    an older long-latency writer (a divide or multiply completing late)
;  - .nf ops in between change nothing
;  - data-dependent bcc mispredicts with flag writers down both paths: the
;    wrong path's versions are discarded (RAT and free-list recovery for both)
;  - long runs of flag writers behind a divide fill the 16 versions of each
;    (rename stalls until retirement frees one: [FLAGS] in the log)
; xorshift-driven, 1500 iterations; the checker compares the flags at every
; retirement.
_start:
        li x1, 0x2545f491             ; generator
        li x2, 1500
        addi x31, x0, 0
        li x4, 0x10001
        addi x3, x0, 3                ; a divisor that makes the divides slow
Lit:    slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        ; X from an add, then NZVC-only writers, then X readers
        add.32 x6, x1, x31            ; writes X
        cmp.16 x6, x1
        and.8z x7, x1, x6
        or.32.nf x8, x7, x1
        mov.32 x9, x1
        btsti.32 x9, 3                ; reads N V C
        rol.16z x10, x9, x1
        addx.32 x11, x6, x1           ; X from the add, Z from rol
        rdccr x12
        add x31, x31, x12
        ; a long divide writing NZVC, X-only readers behind it
        ori x13, x1, 1
        divu x14, x1, x13              ; base divu: no flags
        divs.16 x6, x13               ; NZVC late (the divider)
        lsl.32 x15, x1, x4            ; reads X only (writes NZVC and X)
        roxl.8z x16, x15, x4          ; X from lsl
        bcc.cs Lc1                    ; NZVC from roxl, not the divide
        xor x31, x31, x16
Lc1:    sel.mi x17, x15, x16
        s.vs x18
        add x31, x31, x17
        add x31, x31, x18
        ; a multiply's NZVC, then sel / bcc on it
        mulu.32 x19, x1, x14
        sel.eq x20, x19, x31
        bcc.hi Lc2
        addi x31, x31, 3
Lc2:    muls.16 x21, x1, x19
        s.lt x22
        add x31, x31, x22
        ; data dependent: flag writers on both paths
        btsti.8 x1, 2                 ; Z = bit 2 clear
        bcc.eq Lp0
        sub.32 x23, x1, x6            ; X and NZVC
        negx.16z x24, x23
        roxr.32 x25, x24, x1
        jal x0, Lj
Lp0:    wrccr x1                      ; X and NZVC from the data
        addx.16.nf x23, x6              ; reads X, writes nothing
        asl.8z x24, x1, x23
        mov.8z x25, x24
Lj:     rdccr x26
        add x31, x31, x26
        xor x31, x31, x25
        ; a guest condition decides a backwards loop: 1..8 passes
        andi x27, x1, 7
        addi x27, x27, 1
Lin:    subi.32 x27, x27, 1
        bcc.ne Lin
        ; flag writers behind a divide: more than 16 in flight
        divu x28, x1, x13
        add.32 x29, x28, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        add.32.nf x29, x29, x1
        cmp.32 x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        cmp.32 x29, x28
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        addx.32 x29, x29, x1
        xor x31, x31, x29
        rdccr x26
        add x31, x31, x26
        ; exhaust the X versions: a divide at the head, then X writers that do not
        ; wait for it (complete, unretired, 15 hold every version with the committed one)
        divu x28, x1, x3
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        addx.32 x29, x1, x29
        ; exhaust the NZVC versions: a slow NZVC writer at the head
        divs.32 x28, x3
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        add.32 x29, x1, x29
        xor x31, x31, x29
        rdccr x26
        add x31, x31, x26
        addi x2, x2, -1
        b.ne x2, x0, Lit
        gexit
