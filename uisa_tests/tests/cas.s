; cas.32: compare-and-swap (the l1d's atomic word RMW, SPARC casa's path):
; successes and failures, displacements, every address space, rd as the
; compare value too, and a lock-free counter loop against plain loads and
; stores to the same and neighbouring words.  The checker compares registers
; at every retirement and memory at the end.
_start:
        li x2, 0x40000                ; buffer
        li x3, 0x11111111
        st.32.h x3, 0(x2)
        st.32.h x3, 4(x2)
        li x4, 0x22222222
        add x5, x3, x0                ; compare: equal
        add x6, x4, x0                ; swap value
        cas.32.h x6, x5, 0(x2)        ; succeeds: [buf] = 0x22222222, x6 = 0x11111111
        ld.32.h x7, 0(x2)
        add x8, x4, x0
        cas.32.gd x8, x5, 0(x2)       ; fails (0x22222222 != 0x11111111): x8 = old
        ld.32.h x9, 0(x2)
        add x10, x3, x0
        cas.32.gp x10, x10, 4(x2)     ; rd is also the compare value: succeeds, stores itself
        addi x11, x0, -1
        cas.32.ga x11, x3, -4(x2)     ; [buf - 4] is 0: fails
        cas.32.h x0, x7, 0(x2)        ; rd = x0: stores 0 when [buf] == x7
        ld.32.h x12, 0(x2)
        ; a counter bumped by cas in a loop, with loads and stores around it
        li x1, 0x2545f491
        addi x13, x0, 300
        addi x20, x2, 8               ; the counter's word (cas reaches +-8 bytes)
        st.32.h x0, 0(x20)
Lc:     slli x5, x1, 13
        xor x1, x1, x5
        srli x5, x1, 17
        xor x1, x1, x5
        slli x5, x1, 5
        xor x1, x1, x5
        ld.32.h x14, 0(x20)           ; the counter
        addi x15, x14, 1
        andi x16, x1, 1
        add x14, x14, x16             ; half the time the compare value is stale
        cas.32.h x15, x14, 0(x20)
        st.32.h x1, 12(x2)            ; the next word
        ld.32.h x17, 12(x2)
        add x18, x18, x15
        xor x18, x18, x17
        addi x13, x13, -1
        b.ne x13, x0, Lc
        ld.32.h x19, 0(x20)
        gexit
