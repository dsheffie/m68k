; expect: illegal instruction
; guest control flow (gbcc, gbz, gjr, ...) needs the 68k front end's guest pc:
; out of scope here, so it decodes as illegal
_start:
        addi x1, x0, 3
        add.32 x2, x1, x1
        gbcc.eq 8
        gexit
