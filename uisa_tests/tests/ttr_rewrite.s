; expect: guest access fault
; a TTR write (csrw: serializing, exec.sv r_csr written at execute) changes the
; outcome of the very next access: with TC.E, rewrite DTT0 to cover each region
; just before touching it (any other access would need the walker), then turn
; on its W bit and store at once.
_start:
        li x1, 0x8000
        csrw tc, x1
        li x10, 0x0000c000            ; 0x00
        li x11, 0x0100c000            ; 0x01
        li x12, 0x0200c000            ; 0x02
        li x2, 0x40000
        li x3, 0x01000000
        li x4, 0x02000000
        addi x5, x0, 0
        addi x6, x0, 10
L:      csrw dtt0, x10
        st.32.gd x5, 0(x2)
        csrw dtt0, x11
        st.32.gd x5, 0(x3)
        csrw dtt0, x12
        st.32.gd x5, 0(x4)
        ld.32.gd x7, 0(x4)
        addi x5, x5, 1
        b.ne x5, x6, L
        ori x12, x12, 4               ; + W
        csrw dtt0, x12
        st.32.gd x5, 0(x4)            ; stop
        halt 1
