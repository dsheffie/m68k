; W3 (FE68K.md "Milestone 2"): walked probes, 4K pages (TC = 0x8000), no
; TTRs: probe.r / probe.w of addresses whose tables are below (URP 0x80000 for
; user function codes, SRP 0x84000 for supervisor ones).  The RTL walks in the
; l1d (mmu040.sv, at the ROB head); the ISS with q800sim's mmu_translate.
; Every MMUSR is checked against the value worked out by hand here (a wrong
; one ends at halt 2) and, with u, by the co-sim.  MMUSR = (pg & ~0xfff) |
; (pg & 0x7e4) | R: no U, no M, the page's own W (not the accumulated WP).
; Covers: valid pages with CM / U1 / G / S / W, PDT 1 and 3, an invalid page,
; indirect descriptors (to a valid page, to an invalid one, to another
; indirect one), a nonzero pointer index, W on the root and the pointer (not
; in the MMUSR, so probe.w is ok by spec probe_ok), invalid root and pointer
; descriptors (UDT 0, 1), every space (.gd .gp .ga .h), user and supervisor,
; .us / .ua chains, rd = x0, and the MMUSR / u used at once by ALU ops.
_start:
        li x1, 0x80000
        csrw urp, x1
        li x1, 0x84000
        csrw srp, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x20000000
        ; pg0: PDT 1, CM 01, U1, G
        probe.r.us.gd x10, 0(x2)
        li x20, 0x00345621
        b.ne x10, x20, fail
        b.nu fail
        probe.w.us.gd x11, 0x1fc(x2)  ; same page
        b.ne x11, x20, fail
        b.nu fail
        addi x12, x11, 1              ; the MMUSR at once
        li x20, 0x00345622
        b.ne x12, x20, fail
        ; pg1: PDT 3, W: a read is ok, a write not
        li x3, 0x20001000
        probe.r.us.gd x13, 0(x3)
        li x20, 0x00346005
        b.ne x13, x20, fail
        b.nu fail
        probe.w.us.gd x14, 0(x3)
        b.ne x14, x20, fail
        b.u fail
        ; pg2: S page, user: not ok either way
        li x4, 0x20002000
        probe.r.us.gd x15, 0(x4)
        li x20, 0x00347081
        b.ne x15, x20, fail
        b.u fail
        ; pg3: invalid
        li x5, 0x20003000
        probe.r.us.gd x16, 0(x5)
        b.ne x16, x0, fail
        b.u fail
        ; pg4: indirect to a valid page (U, M set there: not in the MMUSR)
        li x6, 0x20004000
        probe.w.us.gd x17, 0(x6)
        li x20, 0x00348001
        b.ne x17, x20, fail
        b.nu fail
        ; pg5: indirect to an invalid descriptor
        li x7, 0x20005000
        probe.r.us.gd x18, 0(x7)
        b.ne x18, x0, fail
        b.u fail
        ; pg6: indirect to an indirect descriptor: invalid
        li x8, 0x20006000
        probe.r.us.gd x19, 0(x8)
        b.ne x19, x0, fail
        b.u fail
        ; pg7: W, CM 11, S
        li x9, 0x20007000
        probe.r.us.gd x21, 0(x9)
        li x20, 0x0034b0e5
        b.ne x21, x20, fail
        b.u fail
        ; pg8: indirect to a PDT 3 page
        li x9, 0x20008000
        probe.r.us.gd x21, 0(x9)
        li x20, 0x0034c001
        b.ne x21, x20, fail
        b.nu fail
        ; .ua chains: ok && ok, then one failure clears u for good
        probe.r.us.gd x0, 0(x2)
        probe.w.ua.gd x0, 0(x6)
        b.nu fail
        probe.r.ua.gd x22, 0(x9)
        b.nu fail
        probe.w.ua.gd x22, 0(x3)      ; W: fails
        b.u fail
        probe.r.ua.gd x22, 0(x2)      ; u stays 0
        b.u fail
        ; a nonzero pointer index: VA 0x20045000 (ptr 1, page 5)
        li x3, 0x20045000
        probe.r.us.gp x23, 0(x3)      ; .gp, user: URP (no ITT)
        li x20, 0x0034f001
        b.ne x23, x20, fail
        b.nu fail
        ; W on the pointer (0x22000000) and on the root (0x2a000000): not in
        ; the MMUSR, so probe.w is ok (spec probe_ok)
        li x3, 0x22000000
        probe.w.us.gd x24, 0(x3)
        li x20, 0x0034d001
        b.ne x24, x20, fail
        b.nu fail
        li x3, 0x2a000000
        probe.w.us.h x25, 0(x3)       ; .h: the .gd function code
        li x20, 0x0034e001
        b.ne x25, x20, fail
        b.nu fail
        ; invalid root (0x24000000), pointer (0x26000000), UDT 1 (0x28000000)
        li x3, 0x24000000
        probe.r.us.gd x26, 0(x3)
        b.ne x26, x0, fail
        b.u fail
        li x3, 0x26000000
        probe.r.us.gd x26, 0(x3)
        b.ne x26, x0, fail
        b.u fail
        li x3, 0x28000000
        probe.r.us.gd x26, 0(x3)
        b.ne x26, x0, fail
        b.u fail
        ; .ga: DFC 5 walks SRP's tables (supervisor: the S page is ok), DFC 1 URP's
        addi x1, x0, 5
        csrw dfc, x1
        probe.r.us.ga x27, 0(x2)
        li x20, 0x00350081
        b.ne x27, x20, fail
        b.nu fail
        probe.w.us.ga x27, 0(x4)      ; SRP pg2: S page, supervisor
        li x20, 0x00347081
        b.ne x27, x20, fail
        b.nu fail
        addi x1, x0, 1
        csrw dfc, x1
        probe.r.us.ga x28, 0(x2)
        li x20, 0x00345621
        b.ne x28, x20, fail
        b.nu fail
        addi x1, x0, 6                ; supervisor program
        csrw dfc, x1
        probe.r.us.ga x28, 0(x2)
        li x20, 0x00350081
        b.ne x28, x20, fail
        b.nu fail
        ; supervisor mode: .gd walks SRP's tables
        addi x11, x0, 17
        li x12, 0x2700
        wrg x11, x12
        probe.r.us.gd x29, 0(x2)
        li x20, 0x00350081
        b.ne x29, x20, fail
        b.nu fail
        probe.r.us.gd x29, 0(x5)      ; SRP pg3: not mapped
        b.ne x29, x0, fail
        b.u fail
        wrg x11, x0                   ; user again
        probe.r.us.gd x29, 0(x2)
        li x20, 0x00345621
        b.ne x29, x20, fail
        b.nu fail
        ; TC.E off: the same probes in the ALU, MMUSR 0, ok
        csrw tc, x0
        probe.w.us.gd x30, 0(x4)
        b.ne x30, x0, fail
        b.nu fail
        gexit
fail:   halt 2

; ---- user tables (URP 0x80000) ----
.data 0x80040
.word 0x00081003 0x00081203 0x00000000 0x00081402 0x00081401 0x00081606
.data 0x81000
.word 0x00082003 0x00082303
.data 0x81200
.word 0x00082107
.data 0x81600
.word 0x00082202
.data 0x82000
.word 0x00345621 0x00346007 0x00347089 0x00000000 0x00083002 0x00083006 0x0008300a 0x0034b0e5 0x0008300e
.data 0x82100
.word 0x0034d001
.data 0x82200
.word 0x0034e001
.data 0x82314
.word 0x0034f001
.data 0x83000
.word 0x00348019 0x00349064 0x0008300e 0x0034c003
; ---- supervisor tables (SRP 0x84000) ----
.data 0x84040
.word 0x00085003
.data 0x85000
.word 0x00086003
.data 0x86000
.word 0x00350081 0x00000000 0x00347089
