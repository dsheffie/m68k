; expect: misaligned access
; args: --crack 2 --mmu-ctrl 0x8800
; icq_uncached.s's uncached loads as second uops, then one that misaligns:
; its first uop's write to rd must not commit.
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
