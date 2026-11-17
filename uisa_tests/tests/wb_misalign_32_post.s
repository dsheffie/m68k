; expect: misaligned access
; st.32.post.gd whose store misaligns: the run stops at it, nothing stored,
; the base not written back (the add after the store never retires)
_start:
        li x2, 0x40002
        li x5, 0x11223344
        st.8.h x5, 0(x2)
        st.32.post.gd x5, 4(x2)
        addi x2, x2, 1                ; not reached
        gexit
