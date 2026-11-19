; expect: uncached access in a flow (millicode assist)
; args: --crack 16
; pin: --crack
; The instruction-completion-queue replay problem, and its fix.  CRACK_CASRD
; (decode_uisa.sv, test-only, not exact) makes cas.32 three uops: tmp = rs1 +
; imm; tmp = ld.32 (tmp); the cas -- the shape of a future PLA flow that reads,
; then has a later uop that can fault.  The cas targets the test device's TICK
; through a DTT that is noncachable and write-protected.  Were the read (uop 2)
; let go to the bus, it would count a TICK even though the cas (uop 3) faults
; and the instruction commits nothing -- and a restart would read the device
; again.  The rule (uop.vh in_flow): an uncached guest access by any uop of a
; multi-uop instruction makes no access and traps the instruction to millicode
; (UISA_TT_GFLOW, a stop here).  So the run stops at the cas with the trap, as
; the ISS does, and top.cc's end-of-run device compare finds no extra read:
; TICK and COUNT are exactly the two plain loads'.
_start:
        li x1, 0x5000c044             ; DTT0: 0x50, CM 10, W
        csrw dtt0, x1
        li x9, 0x50f00000
        ld.32.gd x10, 0(x9)           ; TICK = 1 (one uop: at the head, as ever)
        ld.32.gd x11, 4(x9)           ; COUNT = 1
        addi x12, x0, 5
        cas.32.gd x12, x11, 0(x9)     ; uop 2's uncached read: the trap, no access
        halt 1
