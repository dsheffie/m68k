; expect: guest MMU: table walk not implemented
; ITT is for program-FC accesses (.gp), DTT for data (.gd), as q800sim's
; mmu_translate: ITT0 maps 0x00 and no DTT is enabled; with TC.E, .gp loads
; work and the first .gd load of the same address stops (no DTT matches).
_start:
        li x1, 0x0000c000             ; ITT0: 0x00, S both
        csrw itt0, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x40000
        li x3, 0x600d600d
        st.32.h x3, 0(x2)
        ld.32.gp x4, 0(x2)
        ld.16s.gp x5, 2(x2)
        li gsr, 0x2000
        ld.32.gp x6, 0(x2)            ; supervisor program: ITT0 still
        addi x7, x0, 6
        csrw sfc, x7                  ; .ga with SFC 6 (supervisor program): ITT
        ld.32.ga x8, 0(x2)
        ld.32.gd x9, 0(x2)            ; data FC: no DTT: stop
        halt 1
