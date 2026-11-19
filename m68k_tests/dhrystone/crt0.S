/* Freestanding start-up for the m68k Dhrystone image (ooo_core --m68k).
 *
 * The core and the 68040 reference both start at the image's entry with every
 * register zero, in supervisor mode, translation off.  Set the stack, clear
 * .bss, run main, keep its return value in memory (the end-of-run memory
 * compare checks it), and stop with BKPT #0 (0x4848), the end-of-test opword
 * of the m68k test harness (docs/FE68K.md).
 */
	.section .text.start,"ax"
	.globl	_start
_start:
	lea	__stack_top,%sp
	lea	__bss_start,%a0
	lea	__bss_end,%a1
1:	cmp.l	%a1,%a0
	bcc.s	2f
	clr.l	(%a0)+
	bra.s	1b
2:	jsr	main
	move.l	%d0,__exit_code
	bkpt	#0
3:	bra.s	3b
