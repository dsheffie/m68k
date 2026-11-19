; expect: misaligned access
; args: --crack 2 --mmu-ctrl 0x8800 --cacr 0
; icq_uncached.s's uncached hidden loads as flows, then a guest load that is
; both uncached (CACR.DE off: an uncached access in a flow, uop.vh in_flow)
; and misaligned: the misalignment is its fault (l1d.sv checks it first, as
; the ISS), and its first uop's write to rd (rd = rs1 + imm) must not commit.
_start:
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 40
L:      st.32.h x3, 0(x9)
        ld.32.h x5, 0(x9)
        b.ne x5, x3, fail
        addi x3, x3, 1
        b.ne x3, x4, L
        li x5, 0x600dcafe
        ld.32.gd x5, 2(x9)
        gexit
fail:   halt 1
