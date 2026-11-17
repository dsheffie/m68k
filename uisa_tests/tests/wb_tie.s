; expect: illegal instruction
; st.32.pre.h with rd (x4) != rs1 (x2): the tie is violated, so it is illegal
_start:
        li x2, 0x40000
        li x5, 0x55
        st.32.pre.h x5, 4(x2)          ; a good one first
Lbad:   gexit                          ; overwritten below: st.32.pre.h x5, 4(x2) with rd = x4
.data 0x1014
.word 0xf0408504
