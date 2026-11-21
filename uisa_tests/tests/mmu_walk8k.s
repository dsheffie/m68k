; W3: walked probes with 8K pages (TC = 0xc000, P): the page index is
; VA[17:13], the page table at the pointer descriptor & ~0x7f (here 0x92080:
; with 4K pages it would be 0x92000), and the MMUSR's page is pg & ~0x1fff
; (a descriptor with bit 12 set keeps it out).  Both halves of an 8K page
; give its MMUSR; an indirect descriptor; the last entry of a table.  The
; TC.P switch to 4K pages on the same tables changes every answer.
_start:
        li x1, 0x90000
        csrw urp, x1
        csrw srp, x1
        li x1, 0xc000
        csrw tc, x1
        li x2, 0x20000000
        probe.r.us.gd x10, 0(x2)      ; pg0: 0x00355621
        li x20, 0x00354621
        b.ne x10, x20, fail
        b.nu fail
        li x3, 0x20001000             ; the upper half of the same 8K page
        probe.w.us.gd x11, 0(x3)
        b.ne x11, x20, fail
        b.nu fail
        li x3, 0x20002000             ; pg1: 0x00356007 (W)
        probe.w.us.gd x12, 0(x3)
        li x20, 0x00356005
        b.ne x12, x20, fail
        b.u fail
        li x3, 0x20004000             ; pg2: invalid
        probe.r.us.gd x13, 0(x3)
        b.ne x13, x0, fail
        b.u fail
        li x3, 0x20007ffc             ; pg3: indirect to 0x00357001
        probe.r.us.gd x14, 0(x3)
        li x20, 0x00356001
        b.ne x14, x20, fail
        b.nu fail
        li x3, 0x2003e000             ; pg31, the last entry
        probe.r.us.gd x15, 0(x3)
        li x20, 0x00358001
        b.ne x15, x20, fail
        b.nu fail
        ; supervisor, .ga DFC 5 (SRP = URP here)
        addi x1, x0, 5
        csrw dfc, x1
        probe.r.us.ga x16, 0(x2)
        li x20, 0x00354621
        b.ne x16, x20, fail
        b.nu fail
        ; 4K pages on the same tables: the page table is 0x92000 (& ~0xff),
        ; indexed by VA[17:12]: VA 0x20020000 is entry 32 (0x92080, the 8K
        ; table's pg0), VA 0x20000000 entry 0 (0x92000: 0x00359001)
        li x1, 0x8000
        csrw tc, x1
        probe.r.us.gd x17, 0(x2)
        li x20, 0x00359001
        b.ne x17, x20, fail
        b.nu fail
        li x3, 0x20020000
        probe.r.us.gd x18, 0(x3)
        li x20, 0x00355621
        b.ne x18, x20, fail
        b.nu fail
        gexit
fail:   halt 2

.data 0x90040
.word 0x00091003
.data 0x91000
.word 0x00092083
.data 0x92000
.word 0x00359001
.data 0x92080
.word 0x00355621 0x00356007 0x00000000 0x00093002
.data 0x920fc
.word 0x00358001
.data 0x93000
.word 0x00357001
