; expect: illegal instruction
; a word that is no uisa encoding (0xffffffff is st.32.post.ga since the
; writeback stores are implemented)
_start:
        addi x1, x0, 3
        la x2, Lbad
        jalr x0, x2, 0
        gexit
Lbad:   gexit                         ; overwritten below with 0xc4000000 (major 49: unassigned; 48 is FP since FP1)
.data 0x1014
.word 0xc4000000
