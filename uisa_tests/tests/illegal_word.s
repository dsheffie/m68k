; expect: illegal instruction
; a word that is no uisa encoding (0xffffffff is st.32.post.ga since the
; writeback stores are implemented)
_start:
        addi x1, x0, 3
        la x2, Lbad
        jalr x0, x2, 0
        gexit
Lbad:   gexit                         ; overwritten below with 0xcc000000 (major 51: unassigned; 48-50 are FP)
.data 0x1014
.word 0xcc000000
