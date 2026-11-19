; expect: guest access fault
; args: --crack 32
; A serialized cas flow whose cas -- uop 2 (imm[2] set) -- is a guest access
; fault (a TTR W region, cached): nothing of the instruction commits.
_start:
        li x1, 0x0000c024             ; DTT0: 0x00, CM 01, W
        csrw dtt0, x1
        li x2, 0x40000
        ld.32.gd x5, 0(x2)
        addi x7, x0, 3
        addi x8, x2, -4
        cas.32.gd x7, x5, 4(x8)       ; W: stop, x7 unchanged
        halt 1
