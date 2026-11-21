; args: --walk-um 1
; W3, the U / M path (top.cc --walk-um, test only): every walked probe sets
; U / M as an access's walk would -- in the RTL by the L2 inside each table
; read (l2.sv pte_set: by descriptor kind), in the ISS by q800sim's
; mmu_translate (probe = false) -- so the descriptors read back below, and the
; final memory compare, check the L2's writes against q800sim's: U on a valid
; root / pointer; U (and M for probe.w) on a page that does not fault; never
; on an indirect descriptor (only on the page it names); nothing on the page
; for a user access to an S page, a write to a W page, or a write under a
; write-protecting pointer (the accumulated WP); U on the root only when the
; pointer is invalid.  MMUSR and u are as without --walk-um.
_start:
        li x1, 0xb0000
        csrw urp, x1
        li x1, 0xb4000
        csrw srp, x1
        li x1, 0x8000
        csrw tc, x1
        li x2, 0x20000000
        probe.r.us.gd x10, 0(x2)      ; pg0: U everywhere
        li x3, 0x20001000
        probe.w.us.gd x11, 0(x3)      ; pg1: U and M
        li x3, 0x20002000
        probe.w.us.gd x12, 0(x3)      ; pg2, W: no page write
        li x3, 0x20003000
        probe.r.us.gd x13, 0(x3)      ; pg3, S, user: no page write
        li x3, 0x20004000
        probe.w.us.gd x14, 0(x3)      ; pg4 indirect: U M on 0xb3000 only
        li x3, 0x20005000
        probe.r.us.gd x15, 0(x3)      ; pg5 indirect to invalid: nothing
        li x3, 0x22000000
        probe.w.us.gd x16, 0(x3)      ; W pointer: root, pointer U; page none
        probe.r.us.gd x17, 0(x3)      ; ... a read: page U
        li x3, 0x24000000
        probe.r.us.gd x18, 0(x3)      ; invalid pointer: root U only
        addi x1, x0, 5
        csrw dfc, x1
        li x3, 0x20003000
        probe.w.us.ga x19, 0(x3)      ; supervisor S page (SRP's): U M
        ; read every descriptor back (the co-sim compares)
        li x4, 0xb0040
        ld.32.h x20, 0(x4)
        ld.32.h x21, 4(x4)
        ld.32.h x22, 8(x4)
        li x4, 0xb1000
        ld.32.h x23, 0(x4)
        li x4, 0xb1200
        ld.32.h x24, 0(x4)
        li x4, 0xb2000
        ld.32.h x25, 0(x4)
        ld.32.h x26, 4(x4)
        ld.32.h x27, 8(x4)
        ld.32.h x28, 12(x4)
        ld.32.h x29, 16(x4)
        ld.32.h x30, 20(x4)
        li x4, 0xb3000
        ld.32.h x31, 0(x4)
        ld.32.h x5, 4(x4)
        li x4, 0xb2100
        ld.32.h x6, 0(x4)
        li x4, 0xb4040
        ld.32.h x7, 0(x4)
        li x4, 0xb5000
        ld.32.h x8, 0(x4)
        li x4, 0xb6000
        ld.32.h x9, 12(x4)
        ; the U / M bits this test expects: check a few by hand too
        andi x1, x20, 8               ; root U
        b.eq x1, x0, fail
        andi x1, x26, 0x18            ; pg1 U M
        addi x2, x0, 0x18
        b.ne x1, x2, fail
        andi x1, x27, 0x18            ; pg2 (W) untouched
        b.ne x1, x0, fail
        andi x1, x29, 0x18            ; the indirect descriptor untouched
        b.ne x1, x0, fail
        andi x1, x31, 0x18            ; ... the page it names: U M
        b.ne x1, x2, fail
        andi x1, x6, 0x18             ; under the W pointer: U only (the read)
        addi x2, x0, 8
        b.ne x1, x2, fail
        gexit
fail:   halt 2

.data 0xb0040
.word 0x000b1003 0x000b1203 0x000b1402
.data 0xb1000
.word 0x000b2003
.data 0xb1200
.word 0x000b2107
.data 0xb2000
.word 0x00345001 0x00346003 0x00347007 0x00348081 0x000b3002 0x000b3006
.data 0xb2100
.word 0x00349001
.data 0xb3000
.word 0x0034a001 0x00000004
.data 0xb4040
.word 0x000b5003
.data 0xb5000
.word 0x000b6003
.data 0xb6000
.word 0x00000000 0x00000000 0x00000000 0x0034b081
