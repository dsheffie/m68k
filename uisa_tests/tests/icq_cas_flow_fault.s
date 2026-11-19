; expect: misaligned access
; args: --crack 32
; A serialized cas flow (CRACK_CASEA, icq_cas_flow.s) whose cas -- uop 3 --
; misaligns, after cas flows that commit: the whole instruction is discarded
; in WAIT_FOR_SERIALIZE_AND_RESTART (its earlier uops leave the ROB
; unretired), the run stops at its pc, rd is unchanged and memory untouched.
_start:
        li x2, 0x40000
        li x3, 0x11111111
        st.32.h x3, 0(x2)
        addi x4, x0, 9
        cas.32.gd x4, x3, 0(x2)       ; uop 3: succeeds
        ld.32.gd x5, 0(x2)
        addi x6, x0, 3
        cas.32.gd x6, x5, 4(x2)       ; uop 2: fails ([buf + 4] is 0)
        addi x7, x0, 77
        addi x8, x2, 2
        cas.32.gd x7, x5, 0(x8)       ; uop 3, misaligned: stop
        halt 1
