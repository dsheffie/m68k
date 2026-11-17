; expect: misaligned access
; st.16.pre.gp whose store misaligns: the run stops at it, nothing stored,
; the base not written back (the add after the store never retires)
_start:
        li x2, 0x40000
        li x5, 0x11223344
        st.32.h x5, 0(x2)
        st.16.pre.gp x5, 1(x2)
        addi x2, x2, 1                ; not reached
        gexit
