; The probes (U_PROBE, exec.sv w_pr_*; uisa_iss.hh probe()): rd = the 68040
; MMUSR from the transparent translation registers, as q800sim cpu.cc
; mmu_translate computes it for a TTR match -- (va & 0xfffff000) | T | R |
; (tt & 4) W | (tt & 0x60) CM | (tt & 0x300) U1 U0 (the TTR's CM, bits 6:5, copied
; unchanged, as on the 68040) -- and 0 with
; TC.E = 0 and no match; ok (spec probe_ok, with the TC.E = 0 rule) into u for
; .us, u && ok for .ua.  Every value is checked here and by the co-sim (rd and
; the committed u).  TC.E = 1 with no match is u_probe_walk.s.
_start:
        li x1, 0x4000c364             ; DTT0: 0x40, S either, U1 U0, CM 11, W
        csrw dtt0, x1
        li x1, 0x6000a020             ; DTT1: 0x60, supervisor only, CM 01
        csrw dtt1, x1
        li x1, 0x5000c040             ; ITT0: 0x50, S either, CM 10
        csrw itt0, x1
        li x2, 0x40001230
        li x3, 0x50000ff0
        li x4, 0x60abc000
        li x5, 0x00040000             ; no TTR (TC.E = 0: untranslated)
        ; DTT0 (user .gd: S either matches): T R W CM U, ok for a read
        probe.r.us.gd x10, 16(x2)
        li x20, 0x40001367
        b.ne x10, x20, fail
        b.nu fail
        ; ... a write probe of the W region fails (the same MMUSR)
        probe.w.us.gd x11, 16(x2)
        b.ne x11, x20, fail
        b.u fail
        ; .h probes as .gd (the uisa model's fc_space default)
        probe.r.us.h x12, 16(x2)
        b.ne x12, x20, fail
        b.nu fail
        ; .gp: the program FC checks ITT0 (CM 10 -> 0x40), not the DTTs
        probe.w.us.gp x13, 12(x3)
        li x20, 0x50000043
        b.ne x13, x20, fail
        b.nu fail
        probe.r.us.gp x14, 16(x2)     ; DTT0's region, program FC: no ITT -> 0
        b.ne x14, x0, fail
        b.nu fail                     ; TC.E = 0, no TTR: ok, u = 1
        ; .gd on ITT0's region: no DTT -> 0, ok
        probe.w.us.gd x15, 12(x3)
        b.ne x15, x0, fail
        b.nu fail
        ; DTT1 is supervisor only: user .gd misses it (0, ok), .ga with DFC 5
        ; matches (CM 01 -> 0x20), DFC 1 misses
        probe.r.us.gd x16, 8(x4)
        b.ne x16, x0, fail
        b.nu fail
        addi x21, x0, 5
        csrw dfc, x21
        addi x21, x0, 1
        csrw sfc, x21                 ; SFC is not the probes' FC
        probe.w.us.ga x17, 8(x4)
        li x20, 0x60abc023
        b.ne x17, x20, fail
        b.nu fail
        csrw dfc, x21                 ; DFC 1: user data
        addi x21, x0, 5
        csrw sfc, x21
        probe.w.us.ga x18, 8(x4)
        b.ne x18, x0, fail
        b.nu fail
        li gsr, 0x2000                ; supervisor: .gd now matches DTT1
        probe.r.us.gd x19, 8(x4)
        li x20, 0x60abc023
        b.ne x19, x20, fail
        b.nu fail
        ; TC.E = 0, no TTR at all: MMUSR 0, u = 1 (the access would succeed)
        probe.w.us.gd x22, 0(x5)
        b.ne x22, x0, fail
        b.nu fail
        ; the .ua chains: u && ok
        probe.r.us.gd x23, 0(x5)      ; true
        probe.r.ua.gd x23, 0(x2)      ; && true
        b.nu fail
        probe.r.us.gd x23, 0(x5)      ; true
        probe.w.ua.gd x23, 0(x2)      ; && false (W)
        b.u fail
        probe.w.us.gd x23, 0(x2)      ; false
        probe.r.ua.gd x23, 0(x5)      ; && true
        b.u fail
        probe.w.ua.gd x23, 0(x5)      ; false && true
        b.u fail
        probe.r.us.gd x23, 0(x5)
        probe.r.ua.gd x23, 0(x5)
        probe.r.ua.gp x23, 0(x3)
        probe.w.ua.h x0, 0(x5)        ; rd = x0: u still written
        b.nu fail
        ; the plain probes (um 0) leave u alone
        probe.w.gd x24, 16(x2)        ; would fail: u stays 1
        li x20, 0x40001367
        b.ne x24, x20, fail
        b.nu fail
        probe.w.us.gd x0, 0(x2)       ; u = 0
        probe.r.gd x25, 0(x5)         ; would succeed: u stays 0
        b.u fail
        gexit
fail:   halt 1
