; expect: guest MMU: table walk not implemented
; DTT match vs no match with TC.E = 1 (exec.sv w_g_*, uisa_iss.hh guest_xlate):
; DTT0 maps VA[31:24] == 0x00 (mask 0), DTT1 0x10-0x1f (base 0x10, mask 0x0f),
; both S "either".  .gd / .ga loads and stores inside them are PA = VA; hidden
; space ignores the TTRs and TC; the first .gd access outside both (0x20000000)
; needs the table walker, which is not built: the run stops there.
_start:
        li x1, 0x0000c000             ; DTT0: base 0x00, mask 0x00, E, S both
        csrw dtt0, x1
        li x1, 0x100fc000             ; DTT1: base 0x10, mask 0x0f, E, S both
        csrw dtt1, x1
        li x1, 0x8000
        csrw tc, x1                   ; TC.E
        li x2, 0x40000
        li x3, 0x1f000000
        li x4, 0x10000010
        li x5, 0x20000000
        li x6, 0x12345678
        st.32.gd x6, 0(x2)
        ld.32.gd x7, 0(x2)
        st.32.gd x7, 8(x3)
        ld.32.gd x8, 8(x3)
        st.16.gd x8, 2(x4)
        ld.16u.gd x9, 2(x4)
        addi x10, x0, 1
        csrw sfc, x10                 ; user data: DTT
        ld.32.ga x11, 8(x3)
        st.32.h x6, 0(x5)             ; hidden: no TTR, no TC
        ld.32.h x12, 0(x5)
        add x13, x7, x8
        ld.32.gd x14, 0(x5)           ; no match, TC.E: the walk stop
        halt 1
