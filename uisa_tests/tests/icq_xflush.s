; args: --crack 15 --xflush-every 7 --xflush-page 0x40000
; asynchronous events land only on instruction boundaries.  uisa has no
; interrupt source (top.cc drives irl only for the sun4m board); the core's
; other asynchronous event, an external page flush (ext_flush_req), enters the
; same way an interrupt does: it replaces an instruction at decode.  Here one
; is requested every 7 cycles while none is outstanding (top.cc --xflush-every),
; writing back and invalidating the page the loop's data is in, while every crackable
; instruction is a multi-uop flow (crack 15, three-uop writeback stores among
; them): it must never land inside a flow (core.sv FLOW SPLIT checks; dec0
; holds it off between a three-uop flow's two pushes) and the co-sim stays clean.
_start:
        li x1, 0x9e3779b9
        li x9, 0x40000
        addi x3, x0, 0
        addi x4, x0, 600
        addi x20, x0, 0
L:      slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        andi x2, x1, 0xff0
        add x2, x2, x9
        st.32.pre.h x1, 4(x2)
        st.16.post.gd x3, 2(x2)
        ld.32.h x8, -6(x2)
        add x20, x20, x8
        andi x7, x8, 2
        b.ne x7, x0, L2
        st.32.h x20, 10(x2)
        ld.16s.gp x10, 10(x2)
        xor x20, x20, x10
L2:     addi x3, x3, 1
        b.ne x3, x4, L
        gexit
