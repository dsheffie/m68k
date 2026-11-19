; args: --crack-pre 3 --crack-post 4 --xflush-every 13
; pin: --crack --crack-pre --crack-post
; Long flows (FLOW_MAX 8, core.sv ICQ; fe_uisa.sv --crack-pre / --crack-post):
; every plain ALU op and guest load is a flow of PRE pads, its uop and POST
; pads (here 3 + 1 + 4 = 8 uops, the most a flow may have).  The loop runs
;   - data-dependent branches (about half mispredict) with long flows behind
;     them on both paths: a restart while a long flow is partly allocated,
;   - runs of long flows back to back (two 8-uop flows fill the 16-entry ROB;
;     the 2-wide retire takes each flow's uops alone),
;   - one-uop instructions (stores, branches) between long flows: the second
;     retire slot takes a whole next flow only behind a one-uop head, its end
;     at window bit FLOW_MAX (ICQ_W = FLOW_MAX + 1),
;   - long guest loads (the load in the middle of the flow) of every size.
; With an external cache flush every 13 cycles (top.cc --xflush-every): the flush op replaces an instruction only between flows, never between a long flow's pushes.  The body is long_flow8.s's
_start:
        li x1, 0x2545f491
        li x9, 0x40000
        addi x3, x0, 0
        li x4, 400
        addi x20, x0, 0
L:      slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x2, x1, 0x3fc
        add x2, x2, x9
        st.32.gd x1, 0(x2)
        add x20, x20, x1
        st.32.gd x20, 4(x2)
        xor x21, x20, x1
        st.16.gd x21, 8(x2)
        ld.32.gd x8, 0(x2)
        add x20, x20, x8
        andi x7, x1, 1
        b.eq x7, x0, La
        ld.16s.gd x10, 8(x2)
        xor x20, x20, x10
        addi x20, x20, 7
        ld.8u.gp x11, 5(x2)
        sub x20, x20, x11
La:     andi x7, x1, 6
        b.ne x7, x0, Lb
        ld.32.ga x12, 4(x2)
        add x20, x20, x12
        st.8.gd x20, 3(x2)
        ori x22, x20, 1
        st.32.gd x22, 12(x2)
        xori x23, x22, 0x55
        st.32.gd x23, 16(x2)
Lb:     addi x3, x3, 1
        b.ne x3, x4, L
        ld.32.gd x21, 0(x9)
        gexit
