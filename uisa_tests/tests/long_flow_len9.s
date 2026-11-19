; expect: assert FLOW LENGTH:
; args: --crack-pre 4 --crack-post 4
; pin: --crack --crack-pre --crack-post
; The FLOW LENGTH checker (core.sv, at allocation): a flow of 4 + 1 + 4 = 9
; uops (fe_uisa.sv long flows) is one more than FLOW_MAX = 8, and the core
; stops the simulation at its first uop past the limit.  The ICQ window
; (FLOW_MAX + 1 ROB entries) could not see such an instruction's end.
_start:
        addi x1, x0, 5
        addi x2, x1, 1
        gexit
