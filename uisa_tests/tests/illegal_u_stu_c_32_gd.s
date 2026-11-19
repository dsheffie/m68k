; expect: illegal instruction
; stu.c.N (a conditional store that also ends a locked sequence) stays
; illegal in the RTL and the ISS: the core has no locked sequences (ldl.N /
; stu.N are illegal too), though the rest of the millicode predicate u's ops
; (the probes, ld.c, st.c, b.u / b.nu) are implemented (u_*.s).
_start:
        li x9, 0x40000
        probe.r.us.gd x5, 0(x9)       ; u = 1 (TC.E = 0, no TTR)
        stu.c.32.gd x5, 0(x9)
        gexit
done:
        gexit
