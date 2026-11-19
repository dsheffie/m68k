; expect: guest MMU: table walk not implemented
; as ttr_s_user.s, the privilege changed through wrg g[17] (the rdg/wrg replay
; writes gsr: serializing) and a load into gsr; S field "either" (10 and 11)
; matches both.  Ends with a user access to the supervisor-only region.
_start:
        li x1, 0x00004000             ; DTT0: 0x00, S either (10)
        csrw dtt0, x1
        li x1, 0x0100a000             ; DTT1: 0x01, supervisor only
        csrw dtt1, x1
        li x1, 0x0200e000             ; ITT0: 0x02, S either (11)
        csrw itt0, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x40000
        li x3, 0x01000040
        li x4, 0x02000080
        addi x11, x0, 17
        li x12, 0x2700                ; S, IPL 7
        wrg x11, x12                  ; gsr = 0x2700: supervisor
        st.32.gd x12, 0(x3)
        ld.32.gp x5, 0(x4)
        rdg x6, x11
        st.32.gd x0, 0(x2)            ; a word of 0 for the load below
        ld.32.gd gsr, 0(x2)           ; gsr = 0: user (a load into gsr)
        ld.32.gd x7, 0(x2)            ; either: fine
        ld.32.gp x8, 0(x4)            ; either: fine
        wrg x11, x12                  ; supervisor
        ld.32.gd x9, 0(x3)
        wrg x11, x0                   ; user
        ld.32.gd x10, 0(x3)           ; user, supervisor-only region: stop
        halt 1
