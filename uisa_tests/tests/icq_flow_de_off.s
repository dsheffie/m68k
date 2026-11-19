; expect: uncached access in a flow (millicode assist)
; pin: --crack --fold-uisa
; (--fold-uisa pinned off, S7: folded, the writeback store is one uop, not a
; flow, and the uncached store is made rather than trapped)
; CACR.DE off makes every guest access uncached whatever its cache mode, so a
; flow touching plain RAM traps too (exec.sv GFAULT_FLOW uses the cacheability,
; CACR.DE and CM, not the CM alone).  With translation off and no TTR the CM is
; the cachable default.  Single-uop accesses to RAM still work with DE off;
; the writeback store -- always a two-uop flow -- traps with nothing written
; and the base not written back.
_start:
        li x9, 0x40000
        li x10, 0x11223344
        st.32.gd x10, 0(x9)           ; DE on (the testbench default): cached
        ld.32.gd x11, 0(x9)
        b.ne x11, x10, bad
        li x1, 0x80000000
        csrc cacr, x1                 ; DE off
        li x10, 0x55667788
        st.32.gd x10, 4(x9)           ; still fine as single uops
        ld.32.gd x12, 4(x9)
        b.ne x12, x10, bad
        addi x2, x9, 8
        st.32.pre.gd x10, 4(x2)       ; the trap: no store at 0x4000c, x2 kept
        halt 1
bad:
        halt 2
